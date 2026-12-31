-- S231 (owner's design, 2026-12-10): the seeker menu is one row of large
-- portraits per seat (Red, Blue): the twelve Seekers in menu order, then a
-- custom-deck tile for the Deck Importer. A click on a portrait picks that
-- Seeker for the seat and frames it in the seat's colour. Each portrait
-- carries its official faction badge in the corner. A seat's name line shows
-- its pick. The portrait under the pointer pops out, larger, over its tile,
-- with its name on a plate (the owner's option C).
-- The art is hosted on the Steam Cloud; the engine adds it to the save's
-- custom UI assets when missing (Setup.ensure_faction_assets), keeping every
-- asset the mod already has.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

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

---The XML of one tile: from its Panel up to the next tile (or the row's end).
local function tile_of(xml, cap, key)
    local start = xml:find('<Panel id="seeker' .. cap .. "Tile_" .. key .. '"', 1, true)
    assert.is_truthy(start, "no tile for " .. cap .. " " .. key)
    local stop = xml:find("</Panel>", start, true)
    return xml:sub(start, stop)
end

---Record UI.setAttribute calls as "id.attr" -> value (the last write wins).
local function record_writes(ui)
    local writes = {}
    rawset(ui, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
    return writes
end

-- AMENDED 2026-12-16 (cards in the panel, design A2): the portraits are 76, not 84, and the rows start
-- after a card wing of 302, so every pinned tile size and pop-out offset below moved. The rule each case
-- checks is unchanged.
describe("S231 seeker menu: a row of portraits per seat", function()
    -- the UI table is edited in place by the B tests, so its two asset functions are put back by hand
    local ui = UI
    local saved_get, saved_set, saved_attr

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        saved_get, saved_set, saved_attr = ui.getCustomAssets, ui.setCustomAssets, ui.setAttribute
    end)

    after_each(function()
        rawset(ui, "getCustomAssets", saved_get)
        rawset(ui, "setCustomAssets", saved_set)
        rawset(ui, "setAttribute", saved_attr)
        _tts_mock.restore()
    end)

    -- AMENDED 2026-12-27 (S351, the Decks screen): the custom-deck tile left the panel; a custom deck is imported
    -- in the seat's half of the Decks screen. A1, A3 and C4 changed with it.
    it("A1. each seat has a tile per Seeker in menu order, and no custom-deck tile", function()
        local xml = Setup.init_ui()
        for _, cap in ipairs({ "Red", "Blue" }) do
            local got = {}
            for key in xml:gmatch('<Button id="seeker' .. cap .. '_(%w+)"') do
                got[#got + 1] = key
            end
            local want = {}
            for i, key in ipairs(KEYS) do
                want[i] = key
            end
            assert.are.same(want, got, cap)
        end
    end)

    it("A2. a tile is the Seeker's own portrait, clickable, with its own badge; all tiles are one size", function()
        local xml = Setup.init_ui()
        for _, cap in ipairs({ "Red", "Blue" }) do
            for _, key in ipairs(KEYS) do
                local tile = tile_of(xml, cap, key)
                assert.is_truthy(tile:find('preferredWidth="76" preferredHeight="76"', 1, true), key)
                assert.is_truthy(
                    tile:find(
                        'id="seeker'
                            .. cap
                            .. "_"
                            .. key
                            .. '" onClick="onSeeker'
                            .. cap
                            .. "_"
                            .. key
                            .. '" onMouseEnter="onSeekerHover" onMouseExit="onSeekerHoverEnd"'
                            .. ' image="engineSeekerPortrait_'
                            .. key
                            .. '"',
                        1,
                        true
                    ),
                    cap .. " " .. key
                )
                assert.is_truthy(tile:find('<Image image="engineSeekerBadge_' .. key .. '"', 1, true), key)
                -- the badge must not swallow the click on the portrait under it
                assert.is_truthy(tile:find('raycastTarget="false"', 1, true), key)
            end
        end
    end)

    it("A3. no custom-deck tile and no click target for it on the panel", function()
        local xml = Setup.init_ui()
        for _, cap in ipairs({ "Red", "Blue" }) do
            assert.is_nil(xml:find('id="seeker' .. cap .. 'Tile_none"', 1, true))
            assert.is_nil(xml:find('onClick="onSeeker' .. cap .. '_none"', 1, true))
        end
    end)

    it("A4. every image the menu names is an asset the engine registers, with a Steam Cloud address", function()
        local xml = Setup.init_ui()
        local known, count = {}, 0
        for _, a in ipairs(Setup.faction_assets()) do
            assert.is_nil(known[a.name], a.name .. " twice")
            known[a.name] = a.url
            count = count + 1
            assert.is_truthy(a.url:find("^https://steamusercontent%-a%.akamaihd%.net/ugc/%d+/%x+/$"), a.name)
        end
        -- 12 portraits + 12 badges + the custom-deck tile + 6 landing menu images + the panel's background
        -- AMENDED 2026-12-28 (S387): + the Decks loading card's 24 matchup pictures (12 Seekers x red / blue): 56
        -- + the Deck Workshop menu icon: 57; + the Malediction Stats logo and the magnifier: 59
        -- AMENDED 2026-12-29: + the Top ranked icon (was 59); S407: + the Male Lab icon; S407 round 5: + the eight
        -- credit badge: 69
        -- AMENDED S418: 72 (+ S417's shine, engineShine, which had left this at 69; + the two Male Lab pictures by
        -- source, engineMenu_malelab_mstats / engineMenu_malelab_mgg)
        assert.are.equal(72, count)
        local used = {}
        for name in xml:gmatch('image="([%w_]+)"') do
            assert.is_truthy(known[name], name .. " is not registered")
            used[name] = true
        end
        for name in pairs(known) do
            -- the landing menu's images (engineMenu_*) are shown by lua/ui.lua; s233 checks them
            -- AMENDED 2026-12-28 (S387): the matchup pictures (engineSeekerVs_*) are shown by lua/decks_ui.lua's
            -- loading card; s387 checks them
            assert.is_truthy(
                -- AMENDED S418: and S417's shine (engineShine) is shown by lua/analyser_ui.lua; s417 checks it
                used[name] or name:find("^engineMenu_") or name:find("^engineSeekerVs_") or name == "engineShine",
                name .. " is registered and never shown"
            )
        end
    end)

    it("C1. a pick frames the tile in the seat's colour and names the Seeker; the old pick is cleared", function()
        local writes = record_writes(ui)
        Setup.select_seeker("red", "nartak")
        assert.are.equal("#FF4444", writes["seekerRedTile_nartak.color"])
        assert.are.equal("Nar'Tak Bluebane", writes["seekerRedName.text"])
        assert.are.equal("engineSeekerBadge_nartak", writes["seekerRedNameBadge.image"])
        Setup.select_seeker("red", "sigrith")
        assert.are.equal("#2a2a40", writes["seekerRedTile_nartak.color"])
        assert.are.equal("#FF4444", writes["seekerRedTile_sigrith.color"])
        assert.are.equal("Sigrith Andravos", writes["seekerRedName.text"])
        assert.is_nil(writes["seekerBlueName.text"])
        Setup.select_seeker("blue", "none")
        assert.are.equal("#4488FF", writes["seekerBlueTile_none.color"])
        assert.are.equal("Custom deck (Deck Importer)", writes["seekerBlueName.text"])
        assert.are.equal("engineSeekerTile_custom", writes["seekerBlueNameBadge.image"])
        assert.are.same({ red = "sigrith", blue = "none" }, Setup.get_seeker_selection())
    end)

    it("C2. the pointer over a portrait pops it out over its tile with a name plate; leaving hides it", function()
        local writes = record_writes(ui)
        Setup.select_seeker("blue", "jonru")
        onSeekerHover(nil, nil, "seekerBlue_morrida")
        assert.are.equal("engineSeekerPortrait_morrida", writes["seekerBluePopArt.image"])
        assert.are.equal("engineSeekerBadge_morrida", writes["seekerBluePopBadge.image"])
        assert.are.equal("Countess Morrida", writes["seekerBluePopName.text"])
        assert.are.equal("true", writes["seekerBluePop.active"])
        -- morrida is the 7th tile: centred on it (16 + 6 * 90 + 42 - 78), on the Blue row (238 + 42 - 78)
        assert.are.equal("770 -190", writes["seekerBluePop.offsetXY"])
        -- the seat's name line stays on its pick
        assert.are.equal("Mad Jonru, Starving Maw", writes["seekerBlueName.text"])
        onSeekerHoverEnd(nil, nil, "seekerBlue_morrida")
        assert.are.equal("false", writes["seekerBluePop.active"])
        assert.is_nil(writes["seekerRedPop.active"])
    end)

    it("C3. a late 'left' for a tile the pointer already moved on from keeps the new pop-out", function()
        local writes = record_writes(ui)
        onSeekerHover(nil, nil, "seekerRed_auric")
        onSeekerHover(nil, nil, "seekerRed_ingor")
        onSeekerHoverEnd(nil, nil, "seekerRed_auric")
        assert.are.equal("true", writes["seekerRedPop.active"])
        -- a name with an epithet goes on two lines, the epithet smaller
        assert.are.equal("In'Gor\n<size=11>the Spiritbound</size>", writes["seekerRedPopName.text"])
        assert.are.equal("524 -62", writes["seekerRedPop.offsetXY"]) -- the 4th tile: 16 + 3 * 90 + 42 - 78
        onSeekerHoverEnd(nil, nil, "seekerRed_ingor")
        assert.are.equal("false", writes["seekerRedPop.active"])
    end)

    it("C4. the pop-out stays inside the panel at the first tile; the gone custom-deck tile has no pop-out", function()
        local writes = record_writes(ui)
        onSeekerHover(nil, nil, "seekerRed_sigrith")
        assert.are.equal("306 -62", writes["seekerRedPop.offsetXY"])
        assert.are.equal("#FFFFFFFF", writes["seekerRedPopBadge.color"])
        onSeekerHoverEnd(nil, nil, "seekerRed_sigrith")
        -- S351 took the custom-deck tile off the panel (A3): a hover on its old id is not a tile and writes nothing
        local after = record_writes(ui)
        onSeekerHover(nil, nil, "seekerRed_none")
        onSeekerHover(nil, nil, "seekerBlue_none")
        assert.is_nil(next(after))
    end)

    it("C5. a hover on anything that is not a tile writes nothing", function()
        local writes = record_writes(ui)
        onSeekerHover(nil, nil, "seekerConfirm")
        onSeekerHover(nil, nil, "seekerRed_nobody")
        onSeekerHover(nil, nil, nil)
        assert.is_nil(next(writes))
    end)

    it("C6. nothing in a pop-out takes the pointer, and both are drawn after the rows", function()
        local xml = Setup.init_ui()
        local rows_end = xml:find("</VerticalLayout>", 1, true)
        for _, cap in ipairs({ "Red", "Blue" }) do
            local start = xml:find('<Panel id="seeker' .. cap .. 'Pop" active="false"', 1, true)
            assert.is_true(start > rows_end, cap)
            local stop = xml:find("  </Panel>", start, true)
            local block = xml:sub(start, stop)
            local elements, quiet = 0, 0
            for tag in block:gmatch("<(%a+) ") do
                elements = elements + 1
                assert.is_truthy(tag)
            end
            for _ in block:gmatch('raycastTarget="false"') do
                quiet = quiet + 1
            end
            assert.are.equal(5, elements, cap)
            assert.are.equal(elements, quiet, cap)
        end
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
        -- AMENDED 2026-12-16: 33, was 32 (one more: the panel's background, engineSeekerPanelArt)
        -- AMENDED 2026-12-28 (S387): 57, the 24 matchup pictures added
        -- AMENDED 2026-12-29: + the Top ranked icon; S407: + the Male Lab icon; round 5: + the eight credit badges
        -- AMENDED S418: 73 (+ S417's shine; + the two Male Lab pictures by source)
        assert.are.equal(73, #stored)
        assert.are.equal("Splash", stored[1].name)
        assert.are.equal("https://example.invalid/splash", stored[1].url)
        local names = {}
        -- AMENDED: was 60; S407: 62 (+ Male Lab); round 5: 70 (+ the eight badges); AMENDED S418: 73
        for i = 2, 73 do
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
        -- AMENDED 2026-12-28 (S387): 56, the 24 matchup pictures added
        -- AMENDED 2026-12-29: + the Top ranked icon (was 59); S407: + the Male Lab icon; round 5: + the eight
        -- credit badges
        -- AMENDED S418: 72 (+ S417's shine; + the two Male Lab pictures by source)
        assert.are.equal(72, #stored)
        assert.are.equal(first.url, stored[1].url)
    end)

    it("B5. the art is asked for again while the menu is open, and not after it closes", function()
        local stored = { { name = "Splash", url = "https://example.invalid/splash", type = 0 } }
        local sets = {}
        rawset(ui, "getCustomAssets", function()
            return stored
        end)
        rawset(ui, "setCustomAssets", function(list)
            sets[#sets + 1] = list
        end)
        local waits = {}
        local real_time = Wait.time
        rawset(Wait, "time", function(fn, seconds)
            waits[#waits + 1] = { fn = fn, seconds = seconds }
        end)

        Setup.schedule_seeker_art_retries()
        rawset(Wait, "time", real_time)

        assert.are.equal(#Setup.SEEKER_ART_RETRY_AT, #waits)
        assert.are.equal(Setup.SEEKER_ART_RETRY_AT[1], waits[1].seconds)
        waits[1].fn()
        assert.are.equal(1, #sets, "a retry hands TTS the list again")
        assert.are.same(stored, sets[1])
        assert.are_not.equal(stored, sets[1], "a copy, not the table TTS returned")
        Setup.stop_seeker_art_retries()
        waits[2].fn()
        assert.are.equal(1, #sets, "nothing is written once the menu has closed")
    end)

    it("B6. an empty asset list is not written back", function()
        local sets = 0
        rawset(ui, "getCustomAssets", function()
            return {}
        end)
        rawset(ui, "setCustomAssets", function()
            sets = sets + 1
        end)
        assert.is_false(Setup.refresh_seeker_art())
        assert.are.equal(0, sets)
    end)

    it("B4. no asset API (an older game build): nothing throws, nothing is written", function()
        rawset(ui, "getCustomAssets", nil)
        assert.is_false(Setup.ensure_faction_assets())
    end)
end)
