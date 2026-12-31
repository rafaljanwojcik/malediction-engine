-- S418 (owner, 2026-12-30): a Male Lab pick's LIST ICON shows where that pick started. The Male Lab icon with the
-- source's mark in a circle at its lower right: the Malediction Stats mark for a pick that started from a Malediction
-- Stats list (the generated `from` "mstats"), the malediction.gg mark for one that started from a top-ranked list
-- ("ranked"); the plain Male Lab icon otherwise. The Decks screen's deck icons (human and bot halves) and the Deck
-- Workshop's counter column follow it; the Hard opponent's style "Strategist (Male Lab)" and the small credit badges do
-- not. The picture is read from the same place as the icon's second line, so the two cannot disagree.
require("config")
require("cards")
require("card_id_map_overrides")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("data.card_spawn_db")
require("data.deck_lists")
require("data.workshop_data")
require("deck_build")
require("workshop_build")
require("workshop_analysis")
require("workshop_counter")
require("loading")
require("ui")
require("setup")
require("decks_ui")
require("analyser_ui")
require("setup_compat")
require("flow")
require("main")

local D = DecksUI
local A = AnalyserUI
local UGC = "https://steamusercontent-a.akamaihd.net/ugc/"
local PLAIN = "engineMenu_malelab"
local PIC_MSTATS = "engineMenu_malelab_mstats"
local PIC_MGG = "engineMenu_malelab_mgg"
-- AMENDED 2026-12-30 (owner): the pictures are now the SOURCE's icon with the Male Lab mark in the corner
local URL_MSTATS = UGC .. "10384523141653192772/BC49D1C3E12A8755660076AE870120DADAB1CD04/"
local URL_MGG = UGC .. "13134433794045244594/A517D700AC9D772EAF30ECACC77CC281CBFCD6EB/"
local KEYS = {
    "sigrith",
    "auric",
    "thundersteps",
    "ingor",
    "nartak",
    "vorendal",
    "morrida",
    "polinore",
    "londriel",
    "jonru",
    "griza",
    "liena",
}

---The picture a Seeker's Male Lab pick must show, from the generated data alone.
local function want_pic(key)
    local from = DECK_LISTS[key].malelab[1].from
    if from == "mstats" then
        return PIC_MSTATS
    elseif from == "ranked" then
        return PIC_MGG
    end
    return PLAIN
end

local writes

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

-- (S416) the Workshop's analysis starts on its button; the counter tests press it after each change of the deck
local s416_deck_changed = A._deck_changed
local saved_from = {}

before_each(function()
    A._deck_changed = function()
        s416_deck_changed()
        A.analyse(nil)
    end
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    _G.printToAll = function() end
    Setup.unpack_deck_box = function() end
    rawset(_G, "AgentLink", nil)
    rawset(_G, "Lesson", nil)
    rawset(_G, "Tutorial", nil)
    for _, key in ipairs(KEYS) do
        saved_from[key] = DECK_LISTS[key].malelab[1].from
    end
    record()
    A.close(true)
    A.reset()
    D.reset()
    record()
end)

after_each(function()
    for _, key in ipairs(KEYS) do
        DECK_LISTS[key].malelab[1].from = saved_from[key]
    end
    A._deck_changed = s416_deck_changed
    A.close(true)
    A.reset()
    D.reset()
    rawset(_G, "AgentLink", nil)
    _tts_mock.restore()
end)

describe("S418 R: the two pictures are registered", function()
    it("R1. Setup.faction_assets names both, at the owner's Steam Cloud addresses; the plain icon stays", function()
        local found = {}
        for _, a in ipairs(Setup.faction_assets()) do
            found[a.name] = a.url
        end
        assert.are.equal(URL_MSTATS, found[PIC_MSTATS])
        assert.are.equal(URL_MGG, found[PIC_MGG])
        assert.is_truthy(found[PLAIN])
        assert.are.same({ mstats = PIC_MSTATS, ranked = PIC_MGG }, D.MALELAB_ICON_BY_FROM)
        assert.is_true(D.image_known(PIC_MSTATS))
        assert.is_true(D.image_known(PIC_MGG))
    end)

    it("R2. the run-time path (Setup.ensure_faction_assets) writes both into the save's custom assets", function()
        local stored = {}
        rawset(UI, "getCustomAssets", function()
            return stored
        end)
        rawset(UI, "setCustomAssets", function(list)
            stored = list
        end)
        assert.is_true(Setup.ensure_faction_assets())
        local found = {}
        for _, a in ipairs(stored) do
            found[a.name] = a.url
        end
        assert.are.equal(URL_MSTATS, found[PIC_MSTATS])
        assert.are.equal(URL_MGG, found[PIC_MGG])
    end)

    it(
        "R3. the build's path (scripts/build_lua.py faction_assets, the release save's declaration) names both",
        function()
            local cmd = "python -c \"import sys; sys.path.insert(0, 'scripts'); import build_lua as b; "
                .. '[print(n, u) for n, u in b.faction_assets()]" 2>&1'
            local ph = assert(io.popen(cmd))
            local out = ph:read("a")
            ph:close()
            assert.truthy(out:find(PIC_MSTATS .. " " .. URL_MSTATS .. "\n", 1, true), out)
            assert.truthy(out:find(PIC_MGG .. " " .. URL_MGG .. "\n", 1, true), out)
        end
    )
end)

describe("S418 D: the Decks screen's Male Lab deck icon", function()
    it("D0. the shipped data has picks of both kinds (Sigrith ranked, Thundersteps mstats)", function()
        assert.are.equal("ranked", DECK_LISTS.sigrith.malelab[1].from)
        assert.are.equal("mstats", DECK_LISTS.thundersteps.malelab[1].from)
    end)

    it("D1. a human half, every Seeker: the picture by its pick's source; size, fade and pick unchanged", function()
        local win = tostring(D.ICON_WIN.engineDecks or 46)
        for _, key in ipairs(KEYS) do
            D.reset()
            record()
            D.open({ red = key, blue = "sigrith" })
            assert.are.equal(want_pic(key), writes["engineDecksIconImg_Red_3.image"], key)
            assert.are.equal("true", writes["engineDecksIconImg_Red_3.active"], key)
            assert.are.equal("false", writes["engineDecksIconGlyph_Red_3.active"], key)
            assert.are.equal(win, writes["engineDecksIconImg_Red_3.width"], key)
            assert.are.equal(win, writes["engineDecksIconImg_Red_3.height"], key)
            assert.are.equal("0 0", writes["engineDecksIconImg_Red_3.offsetXY"], key)
            local on = D.icon_available(D.sides.red, "malelab")
            assert.are.equal(on and "#FFFFFFFF" or "#FFFFFF55", writes["engineDecksIconImg_Red_3.color"], key)
            local picked = D.picked_icon(D.sides.red) == "malelab"
            assert.are.equal(picked and D.COLOR.gold or D.COLOR.frame, writes["engineDecksIconRing_Red_3.color"], key)
            if on then
                -- the picture and the second line say the same source
                local from = DECK_LISTS[key].malelab[1].from
                -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
                assert.are.equal("Recommended\n" .. D.MALELAB_LINE2[from], writes["engineDecksIconLabel_Red_3.text"])
            end
        end
    end)

    it("D2. both sources side by side: Sigrith (ranked) shows malediction.gg, Thundersteps (mstats) Stats", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal(PIC_MGG, writes["engineDecksIconImg_Red_3.image"])
        assert.are.equal("#FFFFFFFF", writes["engineDecksIconImg_Red_3.color"])
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Red_3.color"])
        assert.are.equal(PIC_MSTATS, writes["engineDecksIconImg_Blue_3.image"])
        -- Thundersteps' pick is its Malediction Stats list: greyed, faded, not picked
        assert.are.equal("#FFFFFF55", writes["engineDecksIconImg_Blue_3.color"])
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended\nsame as Stats list", writes["engineDecksIconLabel_Blue_3.text"])
        -- the other icons keep their own pictures
        assert.are.equal("engineMenu_mstats", writes["engineDecksIconImg_Blue_2.image"])
    end)

    it("D3. a bot half follows the source too", function()
        State.bot_players = { player2 = true }
        D.open({ red = "thundersteps", blue = "vorendal" })
        assert.are.equal("bot", D.sides.blue.role)
        assert.are.equal(PIC_MGG, writes["engineDecksIconImg_Blue_3.image"])
        assert.are.equal(PIC_MSTATS, writes["engineDecksIconImg_Red_3.image"])
    end)

    it("D4. a half that switches Seeker: the picture follows", function()
        D.open({ red = "sigrith", blue = "auric" })
        assert.are.equal(PIC_MGG, writes["engineDecksIconImg_Red_3.image"])
        D.open({ red = "griza", blue = "auric" })
        assert.are.equal(PIC_MSTATS, writes["engineDecksIconImg_Red_3.image"])
        D.open({ red = "liena", blue = "auric" })
        assert.are.equal(PIC_MGG, writes["engineDecksIconImg_Red_3.image"])
    end)

    it("D5. a pick of unknown source: the plain Male Lab icon and its own second line", function()
        DECK_LISTS.sigrith.malelab[1].from = "elsewhere"
        DECK_LISTS.auric.malelab[1].from = nil
        D.open({ red = "sigrith", blue = "auric" })
        assert.are.equal(PLAIN, writes["engineDecksIconImg_Red_3.image"])
        assert.are.equal(PLAIN, writes["engineDecksIconImg_Blue_3.image"])
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended\n" .. D.ICONS.malelab.line2, writes["engineDecksIconLabel_Red_3.text"])
    end)

    it("D6. a merge picture that is not registered: the plain icon, never a blank", function()
        local saved = D.MALELAB_ICON_BY_FROM.ranked
        D.MALELAB_ICON_BY_FROM.ranked = "engineMenu_no_such_asset"
        D.open({ red = "sigrith", blue = "auric" })
        D.MALELAB_ICON_BY_FROM.ranked = saved
        assert.are.equal(PLAIN, writes["engineDecksIconImg_Red_3.image"])
        assert.are.equal("true", writes["engineDecksIconImg_Red_3.active"])
    end)

    -- AMENDED S419 (owner, 2026-12-30): the Hard half's slot 3 is the Male Lab pick's DECK icon now (its style has
    -- its own icons), and behaves as on a deck half: its picture follows the pick's source (was: the Strategist (Male
    -- Lab) style's plain icon). The old style icon keeps its plain picture for whoever still reads it.
    it("D7. the Hard opponent's Male Lab deck icon follows the pick's source, as on a deck half", function()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        for key, pic in pairs({ sigrith = PIC_MGG, thundersteps = PIC_MSTATS }) do
            D.reset()
            record()
            D.open({ red = "auric", blue = key })
            assert.are.equal("agent", D.sides.blue.role)
            assert.are.equal("malelab", D.ROLE_ICONS.agent[3])
            assert.are.equal(pic, writes["engineDecksIconImg_Blue_3.image"], key)
            -- the human half on the same screen follows its pick too
            assert.are.equal(PIC_MGG, writes["engineDecksIconImg_Red_3.image"], key)
        end
        assert.are.equal(PLAIN, D.ICONS.style_malelab.image)
        assert.are.equal(PLAIN, D.ICONS.malelab.image)
    end)

    it("D8. a locked Workshop test-game half of kind malelab shows its pick's source", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        local ml = DECK_LISTS.sigrith.malelab[1]
        assert.is_true(D.preset({
            red = { seeker = "sigrith", kind = "malelab", name = ml.name, cards = ml.cards },
            blue = {
                seeker = "thundersteps",
                kind = "official",
                name = "Box",
                cards = DECK_LISTS.thundersteps.official.cards,
            },
        }))
        assert.are.equal(PIC_MGG, writes["engineDecksIconImg_Red_3.image"])
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Red_3.color"])
    end)

    it("D9. only icon pictures change: the credit badges keep their own pictures", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        for k, v in pairs(writes) do
            if v == PIC_MGG or v == PIC_MSTATS then
                assert.is_truthy(k:find("^engineDecksIconImg_[%w]+_%d+%.image$"), k)
            end
        end
        local xml = D.get_xml()
        assert.is_nil(xml:find(PIC_MGG, 1, true))
        assert.is_nil(xml:find(PIC_MSTATS, 1, true))
        assert.truthy(xml:find('image="engineMenu_badge_malelab"', 1, true))
    end)
end)

local function import_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return { seeker_name = DECK_LISTS[key].seeker, seeker_key = key, cards = DeckBuild.copy_cards(cards), faces = {} }
end

-- AMENDED S421 (owner, 2026-12-31): the Workshop knows which list scores best against your deck, so it no longer shows
-- the generally recommended list as the recommendation: its slots keep their own source icons and names, never the
-- merged pictures (W1..W6 asserted those; the slots' second lines are spec/s421_recommended_spec.lua B2).
describe("S418 W: the Deck Workshop's counter column", function()
    it("W1. every candidate: the slots keep their own source pictures and names, never a merged picture", function()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        for _ = 1, #(A._cands or {}) do
            for n, key in pairs({ [2] = "mstats", [3] = "counter_mgg" }) do
                local img = writes["engineAnalyserIconImg_Counter_" .. n .. ".image"]
                assert.are_not.equal(PIC_MGG, img)
                assert.are_not.equal(PIC_MSTATS, img)
                assert.are_not.equal(PLAIN, img)
                local label = writes["engineAnalyserIconLabel_Counter_" .. n .. ".text"]
                assert.are.equal(D.ICONS[key].line1, label:match("^[^\n]*"))
            end
            A.another_counter("Red")
        end
    end)
end)
