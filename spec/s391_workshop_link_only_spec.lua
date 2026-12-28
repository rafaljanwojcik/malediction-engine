-- S391 (owner, 2026-12-28): in the Deck Workshop (lua/analyser_ui.lua) your side takes only your own deck, by its
-- malediction.gg link: no Official / Malediction Stats icons and no Seeker cycling in YOUR DECK; the Seeker shown is
-- the loaded deck's. Before a deck is loaded the screen says so: the link row at once, a line where the wall would
-- be, a neutral head, one line in the analysis and counter columns, the counter's icons and the three buttons inert.
-- After a load everything is as for a custom deck before. Beside the link import, a "Build here" MOCK (a Seeker row
-- that only marks a pick, placeholder slots, "0 / 30 cards", a preview line); it changes nothing of the deck, the
-- analysis or the counter, and switching back to "Import by link" restores the real state.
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
require("lua.deck_build")
require("lua.decks_ui")
require("lua.analyser_ui")

local A = AnalyserUI
local C = DecksUI.COLOR
local writes, order

local function record()
    writes, order = {}, {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
        order[#order + 1] = id .. "." .. attr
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

local function deep_copy(t)
    if type(t) ~= "table" then
        return t
    end
    local out = {}
    for k, v in pairs(t) do
        out[k] = deep_copy(v)
    end
    return out
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    record()
    A.close(true)
    A.sides = {}
    record()
end)

after_each(function()
    A.close(true)
    A.sides = {}
    _tts_mock.restore()
end)

describe("S391 X: your column's XML", function()
    it("X1. no deck icons in your column; the counter keeps its three", function()
        local xml = A.get_xml()
        assert.is_nil(xml:find("engineAnalyserIcon%a*_Mine_"))
        assert.is_nil(xml:find("onAnalyserIcon_Mine_", 1, true))
        for n = 1, 3 do
            assert.is_truthy(xml:find('id="engineAnalyserIconRing_Counter_' .. n .. '"', 1, true), n)
            assert.is_nil(rawget(_G, "onAnalyserIcon_Mine_" .. n))
            assert.are.equal("function", type(_G["onAnalyserIcon_Counter_" .. n]))
        end
        assert.is_nil(A.choose_seeker)
    end)

    it("X2. the two ways side by side under the head; the link row moved up into the icons' room", function()
        local xml = A.get_xml()
        local m1 = xml:match('<Button id="engineAnalyserMode_1"[^>]*>')
        local m2 = xml:match('<Button id="engineAnalyserMode_2"[^>]*>')
        assert.are.equal("onAnalyserMode_1", attr(m1, "onClick"))
        assert.are.equal("onAnalyserMode_2", attr(m2, "onClick"))
        assert.are.equal("Import by link", attr(m1, "text"))
        assert.are.equal("Build here (preview)", attr(m2, "text"))
        local x1, y1 = attr(m1, "offsetXY"):match("^(%d+) %-(%d+)$")
        local x2, y2 = attr(m2, "offsetXY"):match("^(%d+) %-(%d+)$")
        assert.are.equal(y1, y2)
        assert.is_true(tonumber(x1) + tonumber(attr(m1, "width")) < tonumber(x2))
        assert.is_true(tonumber(x2) + tonumber(attr(m2, "width")) <= A.COL_W.mine - 14)
        -- under the head (which ends at 62), the link row right under the two
        assert.is_true(tonumber(y1) >= 66)
        local row = xml:match('<Panel id="engineAnalyserCustom"[^>]*>')
        local ry = tonumber(attr(row, "offsetXY"):match("%-(%d+)$"))
        assert.is_true(ry >= tonumber(y1) + tonumber(attr(m1, "height")) and ry <= 130, tostring(ry))
        assert.are.equal("true", attr(row, "active"))
        -- the link row's status line right under it, above the count line
        local st = xml:match('<Text id="engineAnalyserStatus_Mine"[^>]*>')
        local sy = tonumber(attr(st, "offsetXY"):match("%-(%d+)$"))
        assert.is_true(sy >= ry + 28 and sy + tonumber(attr(st, "height")) <= 238, tostring(sy))
        for _, f in ipairs({ "_1", "_2" }) do
            assert.are.equal("function", type(_G["onAnalyserMode" .. f]))
        end
    end)

    it("X3. the empty lines and the mock are declared hidden, the preview line inside the mock", function()
        local xml = A.get_xml()
        for id, text in pairs({
            engineAnalyserEmpty_Mine = "Paste your malediction.gg deck link and press LOAD",
            engineAnalyserEmpty_Counter = "Load your deck to see counter decks",
            engineAnalyserMidEmpty = "Load your deck to see its analysis",
        }) do
            local s = assert(xml:find('<Panel id="' .. id .. '" active="false"', 1, true), id)
            assert.is_truthy(xml:find('text="' .. text .. '"', s, true), id)
        end
        local b = assert(xml:find('<Panel id="engineAnalyserBuild" active="false"', 1, true))
        local pv = assert(xml:find("Preview: building a deck here comes in a later version", 1, true))
        local ring = assert(xml:find('id="engineAnalyserSeekerRing_1"', 1, true))
        local head = assert(xml:find("Cards this Seeker may use", 1, true))
        assert.is_true(b < ring and b < pv and b < head)
        assert.is_truthy(xml:find('id="engineAnalyserBuildCount"', 1, true))
        -- the mock's slots answer no pointer (none starts anything)
        local mock = xml:sub(b, xml:find('id="engineAnalyserCount_Mine"', 1, true))
        -- one labelled row with a single "+" outline per card rank, named and limited by DeckBuild.COPY_LIMIT
        for _, rank in ipairs({ "basic", "elite", "unique" }) do
            local n = DeckBuild.COPY_LIMIT[rank]
            local label = rank:sub(1, 1):upper()
                .. rank:sub(2)
                .. " cards (max "
                .. n
                .. (n == 1 and " copy" or " copies")
            assert.is_truthy(mock:find('text="' .. label, 1, true), label)
        end
        local plus = 0
        for _ in mock:gmatch('text="%+"') do
            plus = plus + 1
        end
        -- one empty outline per row, the place after the row's cards (none in the mock)
        assert.are.equal(3, plus)
        assert.is_truthy(mock:find('text="0 / 30 cards"', 1, true))
        local n = 0
        for tag in mock:gmatch("<%a+[^>]*>") do
            if tag:find("onClick=", 1, true) then
                n = n + 1
                assert.is_truthy(tag:find('onClick="onAnalyserSeeker_%d+"'), tag)
            end
        end
        assert.are.equal(#A.SEEKERS, n)
    end)
end)

describe("S391 E: before a deck is loaded", function()
    it("E1. the empty state: your column, the analysis, the counter and the buttons", function()
        A.open("Red")
        local s = A.sides.mine
        assert.is_nil(s.custom)
        assert.is_nil(s.seeker)
        assert.is_nil(A.sides.counter)
        assert.is_false(A.loaded())
        assert.are.equal("YOUR DECK", writes["engineAnalyserName_Mine.text"])
        assert.are.equal("engineSeekerTile_custom", writes["engineAnalyserPortrait_Mine.image"])
        assert.are.equal("true", writes["engineAnalyserCustom.active"])
        assert.are.equal("true", writes["engineAnalyserEmpty_Mine.active"])
        assert.are.equal("", writes["engineAnalyserCount_Mine.text"])
        for i = 1, A.SLOTS do
            assert.are.equal("false", writes["engineAnalyserCard_Mine_" .. i .. ".active"], i)
            assert.are.equal("false", writes["engineAnalyserCard_Counter_" .. i .. ".active"], i)
        end
        -- the analysis: one line, no numbers, no placeholder text
        assert.are.equal("true", writes["engineAnalyserMidEmpty.active"])
        assert.are.equal("false", writes["engineAnalyserNumbers.active"])
        assert.are.equal("false", writes["engineAnalyserNotes.active"])
        assert.are.equal("false", writes["engineAnalyserMidSub.active"])
        assert.are.equal("false", writes["engineAnalyserNumbersHidden.active"])
        -- the counter: one line, its icons greyed and inert
        assert.are.equal("true", writes["engineAnalyserEmpty_Counter.active"])
        assert.are.equal("COUNTER DECK", writes["engineAnalyserName_Counter.text"])
        assert.are.equal("false", writes["engineAnalyserRule.active"])
        for n = 1, 3 do
            assert.are.equal(C.frame, writes["engineAnalyserIconRing_Counter_" .. n .. ".color"], n)
            assert.are.equal(C.dim, writes["engineAnalyserIconLabel_Counter_" .. n .. ".color"], n)
        end
        for n = 1, 3 do
            record()
            assert.is_false(A.click_icon("counter", n, "Red"))
            _G["onAnalyserIcon_Counter_" .. n]({ color = "Red" })
            assert.is_nil(writes["engineAnalyserStatus_Counter.text"], n)
        end
        -- the three buttons: greyed and inert
        A.close(true)
        record()
        A.open("Red")
        for n = 1, 3 do
            assert.are.equal("false", writes["engineAnalyserAction_" .. n .. ".interactable"], n)
            assert.are.equal(C.dim, writes["engineAnalyserAction_" .. n .. ".textColor"], n)
        end
        for n = 1, 3 do
            record()
            assert.is_false(A.action(n))
            _G["onAnalyserAction_" .. n]({ color = "Red" })
            assert.is_nil(writes["engineAnalyserStatus.text"], n)
        end
    end)

    it("E2. a load: everything as for a custom deck; the Seeker is the deck's, the counter follows", function()
        A.open("Red")
        assert.is_true(A.apply_import(import_of("griza"), nil, nil))
        assert.is_true(A.loaded())
        assert.are.equal("griza", A.sides.mine.seeker)
        assert.are.equal("YOUR DECK - GRIZA", writes["engineAnalyserName_Mine.text"])
        assert.are.equal("engineSeekerPortrait_griza", writes["engineAnalyserPortrait_Mine.image"])
        assert.are.equal("false", writes["engineAnalyserEmpty_Mine.active"])
        assert.are.equal("true", writes["engineAnalyserCard_Mine_1.active"])
        assert.are.equal("false", writes["engineAnalyserMidEmpty.active"])
        assert.are.equal("true", writes["engineAnalyserNumbers.active"])
        assert.are.equal("true", writes["engineAnalyserNotes.active"])
        assert.are.equal("true", writes["engineAnalyserMidSub.active"])
        assert.is_truthy(writes["engineAnalyserDeckLine.text"]:find("Custom, 30 cards", 1, true))
        assert.is_truthy(writes["engineAnalyserDeckLine.text"]:find("Griza", 1, true))
        assert.are.equal(A.counter_for("griza"), A.sides.counter.seeker)
        assert.are.equal("false", writes["engineAnalyserEmpty_Counter.active"])
        assert.are.equal("true", writes["engineAnalyserRule.active"])
        assert.are.equal("true", writes["engineAnalyserCard_Counter_1.active"])
        assert.are.equal(C.gold, writes["engineAnalyserIconRing_Counter_2.color"])
        -- the first load names no switch; a second deck of another Seeker does
        assert.is_nil(writes["engineAnalyserStatus_Mine.text"]:find("switched", 1, true))
        for n = 1, 3 do
            assert.are.equal("true", writes["engineAnalyserAction_" .. n .. ".interactable"], n)
        end
        assert.are.equal("PLAY A TEST GAME: not built yet.", A.action(1))
        assert.is_true(A.apply_import(import_of("thundersteps"), nil, nil))
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("Seeker switched to Thundersteps", 1, true))
        assert.are.equal(A.counter_for("thundersteps"), A.sides.counter.seeker)
        -- the counter's own sources stay as they are
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.are.equal("official", A.choice_of("counter").kind)
    end)

    it("E3. a refused load keeps the empty state; your column offers no other source", function()
        A.open("Red")
        local bad = import_of("griza")
        bad.unknown = { "Nope" }
        assert.is_false(A.apply_import(bad))
        assert.is_false(A.loaded())
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("Custom deck refused", 1, true))
        assert.are.equal("true", writes["engineAnalyserEmpty_Mine.active"])
        assert.is_nil(A.sides.counter)
        for _, key in ipairs({ "official", "mstats", "custom" }) do
            assert.is_false(A.choose("mine", key, "Red"), key)
        end
        assert.is_false(A.click_icon("mine", 1, "Red"))
    end)
end)

describe("S391 B: the Build here mock", function()
    it("B1. the switch: the mock replaces the link row and the wall; Import by link brings them back", function()
        A.open("Red")
        A.apply_import(import_of("griza"), nil, nil)
        assert.are.equal("link", A.mode)
        assert.are.equal(
            C.gold,
            writes["engineAnalyserMode_1.textColor"] and writes["engineAnalyserMode_1.colors"]:match("^[^|]+")
        )
        _G.onAnalyserMode_2({ color = "Red" })
        assert.are.equal("build", A.mode)
        assert.are.equal("true", writes["engineAnalyserBuild.active"])
        assert.are.equal("false", writes["engineAnalyserCustom.active"])
        assert.are.equal("false", writes["engineAnalyserWall_Mine.active"])
        assert.are.equal("false", writes["engineAnalyserStatus_Mine.active"])
        assert.are.equal("false", writes["engineAnalyserCount_Mine.active"])
        assert.are.equal(C.gold, writes["engineAnalyserMode_2.colors"]:match("^[^|]+"))
        assert.are.equal("0 / 30 cards", writes["engineAnalyserBuildCount.text"])
        _G.onAnalyserMode_1({ color = "Red" })
        assert.are.equal("link", A.mode)
        assert.are.equal("false", writes["engineAnalyserBuild.active"])
        assert.are.equal("true", writes["engineAnalyserCustom.active"])
        assert.are.equal("true", writes["engineAnalyserWall_Mine.active"])
        assert.are.equal("true", writes["engineAnalyserStatus_Mine.active"])
        assert.are.equal("true", writes["engineAnalyserCount_Mine.active"])
        assert.are.equal("true", writes["engineAnalyserCard_Mine_1.active"])
        -- before a load too: the empty line comes back with the link row
        A.sides = {}
        A.close(true)
        A.open("Red")
        A.set_mode("build", "Red")
        assert.are.equal("false", writes["engineAnalyserEmpty_Mine.active"])
        A.set_mode("link", "Red")
        assert.are.equal("true", writes["engineAnalyserEmpty_Mine.active"])
    end)

    it("B2. a Seeker pick only marks it; nothing of the deck, the analysis or the counter changes", function()
        A.open("Red")
        A.apply_import(import_of("griza"), nil, nil)
        local before = deep_copy(A.sides)
        record()
        A.set_mode("build", "Red")
        _G.onAnalyserSeeker_3({ color = "Red" })
        assert.are.equal(A.SEEKERS[3], A.build_pick)
        assert.are.equal(C.gold, writes["engineAnalyserSeekerRing_3.color"])
        assert.are.equal(C.frame, writes["engineAnalyserSeekerRing_1.color"])
        assert.is_truthy(writes["engineAnalyserBuildHead.text"]:find("Thundersteps", 1, true))
        _G.onAnalyserSeeker_5({ color = "Red" })
        assert.are.equal(C.frame, writes["engineAnalyserSeekerRing_3.color"])
        A.set_mode("link", "Red")
        assert.are.same(before, A.sides)
        for _, k in ipairs(order) do
            for _, untouched in ipairs({
                "engineAnalyserNumbers",
                "engineAnalyserDeckLine",
                "engineAnalyserType",
                "engineAnalyserBar",
                "engineAnalyserMidEmpty",
                "engineAnalyserCard_Counter",
                "engineAnalyserName_",
                "engineAnalyserPortrait_",
                "engineAnalyserIcon",
                "engineAnalyserAction",
                "engineAnalyserStatus.",
            }) do
                assert.is_nil(k:find(untouched, 1, true) == 1 and k or nil)
            end
        end
        -- a pick outside the mock changes nothing
        assert.is_false(A.pick_build_seeker(2, "Red"))
    end)

    it("B3. the mock hides your wall's zoom and refuses a new one; the counter's still zooms", function()
        A.open("Red")
        A.apply_import(import_of("griza"), nil, nil)
        A.click_card("mine", "engineAnalyserCard_Mine_2", "Red")
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
        A.set_mode("build", "Red")
        assert.are.equal("false", writes["engineAnalyserBig_All.active"])
        assert.is_false(A.hover("mine", "engineAnalyserCard_Mine_1", true, "Red"))
        assert.is_true(A.hover("counter", "engineAnalyserCard_Counter_1", true, "Red"))
    end)

    it("B4. online: another colour cannot switch the way while your deck is private to you", function()
        State.hot_seat = false
        A.open("Red")
        A.apply_import(import_of("griza"), nil, "Red")
        assert.is_false(A.set_mode("build", "Blue"))
        assert.are.equal("link", A.mode)
        assert.is_true(A.set_mode("build", "Red"))
        assert.is_false(A.pick_build_seeker(1, "Blue"))
        assert.is_true(A.pick_build_seeker(1, "Red"))
        -- a reopen starts on the link import
        A.back()
        A.open("Red")
        assert.are.equal("link", A.mode)
    end)
end)
