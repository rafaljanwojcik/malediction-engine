-- S231 (owner's request, 2026-12-10): the seeker menu shows each Seeker's
-- factions as icons before its name. One icon for a single-faction deck, two
-- for a deck that brings a second faction, the Seeker card's own faction
-- first. The rows and their order are unchanged. The four icons are cut from
-- the mod's faction box art and hosted on the Steam Cloud; the engine adds
-- them to the save's custom UI assets when they are missing
-- (Setup.ensure_faction_assets), keeping every asset the mod already has.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- key -> the icons its row must show, in order (deck contents by CARD_DB faction;
-- Griza and Liena have no faction on the Seeker card, so their two are in deck order)
local EXPECT = {
    sigrith = { "Throne" },
    auric = { "Throne", "Primal" },
    thundersteps = { "Primal" },
    ingor = { "Primal", "Fallen" },
    nartak = { "Primal", "Throne" },
    vorendal = { "Fallen" },
    morrida = { "Fallen", "Spheres" },
    polinore = { "Spheres" },
    londriel = { "Spheres", "Throne" },
    jonru = { "Spheres", "Fallen" },
    griza = { "Throne", "Fallen" },
    liena = { "Spheres", "Primal" },
}

---The XML of one seeker's row: from its HorizontalLayout up to its Red button.
local function row_of(xml, key)
    local stop = xml:find('<Button id="seekerRed_' .. key .. '"', 1, true)
    assert.is_truthy(stop, "no row for " .. key)
    local start, at = 1, 1
    while true do
        local s = xml:find("<HorizontalLayout", at, true)
        if not s or s > stop then
            break
        end
        start, at = s, s + 1
    end
    return xml:sub(start, stop - 1)
end

describe("S231 seeker menu: faction icons", function()
    -- the UI table is edited in place by the B tests, so its two asset functions are put back by hand
    local ui = UI
    local saved_get, saved_set

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        saved_get, saved_set = ui.getCustomAssets, ui.setCustomAssets
    end)

    after_each(function()
        rawset(ui, "getCustomAssets", saved_get)
        rawset(ui, "setCustomAssets", saved_set)
        _tts_mock.restore()
    end)

    it("A1. every seeker row shows its factions as icons, the leading faction first", function()
        local xml = Setup.init_ui()
        for key, want in pairs(EXPECT) do
            local row = row_of(xml, key)
            local got = {}
            for name in row:gmatch('<Image image="engineFaction(%a+)"') do
                got[#got + 1] = name
            end
            assert.are.same(want, got, key)
        end
    end)

    it("A2. every row is the same width: two icon slots and the name add up to the old 260", function()
        local xml = Setup.init_ui()
        local keys = { "none" } -- the Skip row too: a row with fewer cells gets wider buttons from the layout
        for key in pairs(EXPECT) do
            keys[#keys + 1] = key
        end
        for _, key in ipairs(keys) do
            local row = row_of(xml, key)
            local total, cells = 0, 0
            for w in row:gmatch('preferredWidth="(%d+)"') do
                total = total + tonumber(w)
                cells = cells + 1
            end
            assert.are.equal(3, cells, key .. ": two icon slots and the name")
            -- the layout's spacing of 4 sits between the three cells
            assert.are.equal(260, total + 4 * (cells - 1), key)
        end
    end)

    it("A3. the Skip row carries no icon", function()
        local xml = Setup.init_ui()
        assert.is_falsy(row_of(xml, "none"):find("<Image", 1, true))
    end)

    it("A4. every icon the menu names is an asset the engine registers, with a Steam Cloud address", function()
        local xml = Setup.init_ui()
        local known = {}
        for _, a in ipairs(Setup.faction_assets()) do
            known[a.name] = a.url
            assert.is_truthy(a.url:find("^https://steamusercontent%-a%.akamaihd%.net/ugc/%d+/%x+/$"), a.name)
        end
        local seen = 0
        for name in xml:gmatch('<Image image="(engineFaction%a+)"') do
            assert.is_truthy(known[name], name .. " is not registered")
            seen = seen + 1
        end
        assert.are.equal(20, seen) -- 4 single-faction rows + 8 two-faction rows
    end)

    it("B1. missing assets are added after the mod's own, which are all kept", function()
        local stored = { { name = "Splash", url = "https://example.invalid/splash" } }
        local sets = 0
        rawset(ui, "getCustomAssets", function()
            return stored
        end)
        rawset(ui, "setCustomAssets", function(list)
            stored = list
            sets = sets + 1
        end)
        assert.is_true(Setup.ensure_faction_assets())
        assert.are.equal(1, sets)
        assert.are.equal(5, #stored)
        assert.are.equal("Splash", stored[1].name)
        assert.are.equal("https://example.invalid/splash", stored[1].url)
        local names = {}
        for i = 2, 5 do
            names[stored[i].name] = stored[i].url
        end
        for _, a in ipairs(Setup.faction_assets()) do
            assert.are.equal(a.url, names[a.name])
        end
    end)

    it("B2. with the assets already present nothing is written (a write reloads the whole UI)", function()
        local stored = {}
        for _, a in ipairs(Setup.faction_assets()) do
            stored[#stored + 1] = { name = a.name, url = a.url }
        end
        local sets = 0
        rawset(ui, "getCustomAssets", function()
            return stored
        end)
        rawset(ui, "setCustomAssets", function()
            sets = sets + 1
        end)
        assert.is_false(Setup.ensure_faction_assets())
        assert.are.equal(0, sets)
    end)

    it("B3. a stale address under one of our names is corrected, once", function()
        local first = Setup.faction_assets()[1]
        local stored = { { name = first.name, url = "https://example.invalid/old" } }
        rawset(ui, "getCustomAssets", function()
            return stored
        end)
        rawset(ui, "setCustomAssets", function(list)
            stored = list
        end)
        assert.is_true(Setup.ensure_faction_assets())
        assert.are.equal(4, #stored)
        assert.are.equal(first.url, stored[1].url)
    end)

    it("B4. no asset API (an older game build): nothing throws, nothing is written", function()
        rawset(ui, "getCustomAssets", nil)
        assert.is_false(Setup.ensure_faction_assets())
    end)
end)
