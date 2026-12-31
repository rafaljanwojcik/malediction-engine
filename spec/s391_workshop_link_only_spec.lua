-- S391 (owner, 2026-12-28): in the Deck Workshop (lua/analyser_ui.lua) your side takes only your own deck, by its
-- malediction.gg link: no Official / Malediction Stats icons and no Seeker cycling in YOUR DECK; the Seeker shown is
-- the loaded deck's. Before a deck is loaded the screen says so: the link row at once, a line where the wall would
-- be, a neutral head, one line in the analysis and counter columns, the counter's icons and the three buttons inert.
-- After a load everything is as for a custom deck before. Beside the link import, a "Build here" MOCK (a Seeker row
-- that only marks a pick, placeholder slots, "0 / 30 cards", a preview line); it changes nothing of the deck, the
-- analysis or the counter, and switching back to "Import by link" restores the real state.
-- AMENDED S395: "Build here" is the real builder now (s395, s396); what stays from S391: switching ways changes
-- nothing of the deck in use, the analysis or the counter, and switching back restores the link view.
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
-- AMENDED S395: the Workshop's builder rules and their data load with the screen (lua/_build_order.txt)
require("lua.data.workshop_data")
require("lua.deck_build")
require("lua.workshop_build")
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
    s416_press_after_change() -- AMENDED S416
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    record()
    A.close(true)
    -- AMENDED S395: A.reset (was A.sides = {}): the builder's list and the counter state are session state too
    A.reset()
    record()
end)

after_each(function()
    A._deck_changed = s416_deck_changed -- AMENDED S416
    A.close(true)
    -- AMENDED S395: A.reset (was A.sides = {}): the builder's list and the counter state are session state too
    A.reset()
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
        -- AMENDED S395: the builder is real: no "(preview)"
        assert.are.equal("Build here", attr(m2, "text"))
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

    -- AMENDED S395: the mock is the builder: no preview line; one "+" outline per rank row (declared hidden, placed
    -- by the paint); the clickable parts are the Seeker row, the tiles, the three "+" and USE THIS DECK
    it("X3. the empty lines and the builder are declared hidden", function()
        local xml = A.get_xml()
        for id, text in pairs({
            engineAnalyserEmpty_Mine = "Paste your malediction.gg deck link and press LOAD, or build a deck here",
            engineAnalyserEmpty_Counter = "Load your deck to see counter decks",
            engineAnalyserMidEmpty = "Load your deck to see its analysis",
        }) do
            local s0 = assert(xml:find('<Panel id="' .. id .. '" active="false"', 1, true), id)
            assert.is_truthy(xml:find('text="' .. text .. '"', s0, true), id)
        end
        local b0 = assert(xml:find('<Panel id="engineAnalyserBuild" active="false"', 1, true))
        assert.is_nil(xml:find("Preview", 1, true))
        local ring = assert(xml:find('id="engineAnalyserSeekerRing_1"', 1, true))
        assert.is_true(b0 < ring)
        assert.is_truthy(xml:find('id="engineAnalyserBuildCount"', 1, true))
        -- AMENDED S412: the builder is declared after the three columns (it draws over the counter column too): it
        -- runs to the lift panels declared after it
        local mock = xml:sub(b0, xml:find('id="engineAnalyserLift_', b0, true))
        -- one labelled row per card rank, named and limited by DeckBuild.COPY_LIMIT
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
        assert.are.equal(3, plus)
        local n = 0
        for tag in mock:gmatch("<%a+[^>]*>") do
            if tag:find("onClick=", 1, true) then
                n = n + 1
                assert.is_truthy(
                    tag:find('onClick="onAnalyserSeeker_%d+"')
                        or tag:find('onClick="onAnalyserTileClick"', 1, true)
                        or tag:find('onClick="onAnalyserPlus_%d"')
                        or tag:find('onClick="onAnalyserUseDeck"', 1, true)
                        or tag:find('onClick="onAnalyserBuildCancel"', 1, true),
                    tag
                )
            end
        end
        -- (AMENDED S412: + the counter builder's Cancel)
        assert.are.equal(#A.SEEKERS + A.BT_SLOTS + 3 + 1 + 1, n)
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
        end
        -- (AMENDED S412: the counter's wall has its own size)
        for i = 1, A.slots("counter") do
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
        -- AMENDED S395: the candidate's source and why lines (was the counter rule's line)
        assert.are.equal("false", writes["engineAnalyserCounterInfo.active"])
        assert.are.equal("false", writes["engineAnalyserAction_4.active"])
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
        -- the buttons: greyed and inert (AMENDED S395: four; AMENDED S412: three, A.ACTION_IDS)
        A.close(true)
        record()
        A.open("Red")
        assert.are.equal(3, #A.ACTION_IDS)
        for _, n in ipairs(A.ACTION_IDS) do
            assert.are.equal("false", writes["engineAnalyserAction_" .. n .. ".interactable"], n)
            assert.are.equal(C.dim, writes["engineAnalyserAction_" .. n .. ".textColor"], n)
        end
        for _, n in ipairs(A.ACTION_IDS) do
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
        -- AMENDED S395: the counter is the first candidate (WorkshopCounter not loaded here: the fallback)
        assert.are.equal(A._fallback_candidates("griza")[1].seeker, A.sides.counter.seeker)
        assert.are.equal("false", writes["engineAnalyserEmpty_Counter.active"])
        assert.are.equal("true", writes["engineAnalyserCounterInfo.active"])
        assert.are.equal("true", writes["engineAnalyserCard_Counter_1.active"])
        assert.are.equal(C.gold, writes["engineAnalyserIconRing_Counter_2.color"])
        -- the first load names no switch; a second deck of another Seeker does
        assert.is_nil(writes["engineAnalyserStatus_Mine.text"]:find("switched", 1, true))
        -- AMENDED S395: the two test games and Build another counter are live; Apply changes waits for the agent
        -- (AMENDED S412: one test game, Play vs Hard, button 2)
        for _, n in ipairs({ 2, 4 }) do
            assert.are.equal("true", writes["engineAnalyserAction_" .. n .. ".interactable"], n)
        end
        assert.are.equal("false", writes["engineAnalyserAction_3.interactable"])
        local saved = rawget(_G, "WorkshopPlay")
        rawset(_G, "WorkshopPlay", nil)
        assert.are.equal(A.NO_PLAY, A.action(2))
        rawset(_G, "WorkshopPlay", saved)
        assert.is_true(A.apply_import(import_of("thundersteps"), nil, nil))
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("Seeker switched to Thundersteps", 1, true))
        assert.are.equal(A._fallback_candidates("thundersteps")[1].seeker, A.sides.counter.seeker)
        -- the counter's own sources stay as they are (AMENDED S395: Top ranked, not Official)
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.are.equal("ranked", A.choice_of("counter").kind)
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

-- AMENDED S395: the mock is the builder (s396 covers what it does); these keep what S391 asked of the switch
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
        -- AMENDED S395: the builder's status line (WorkshopBuild.status)
        assert.are.equal("0 cards (30 to 50): pick a Seeker first", writes["engineAnalyserBuildCount.text"])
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

    -- AMENDED S395: a Seeker pick picks the builder's pool (it is real now); still nothing of the deck in use, the
    -- analysis or the counter changes until USE THIS DECK
    it(
        "B2. a Seeker pick picks the builder's; nothing of the deck in use, the analysis or the counter changes",
        function()
            A.open("Red")
            A.apply_import(import_of("griza"), nil, nil)
            local before = deep_copy(A.sides)
            record()
            A.set_mode("build", "Red")
            _G.onAnalyserSeeker_3({ color = "Red" })
            assert.are.equal(A.SEEKERS[3], A.build.seeker)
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
            -- a pick outside the builder changes nothing
            assert.is_false(A.pick_build_seeker(2, "Red"))
        end
    )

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
