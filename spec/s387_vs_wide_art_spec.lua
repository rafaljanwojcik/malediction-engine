-- S387 (owner's second review, item B): the loading card's matchup without the "VS" letters. Each Seeker gets one
-- wide pre-blurred picture filling its side of the card at full height and fading out toward the middle, so the
-- two blend; the bar, its line and START THE GAME sit on a dark see-through plate only as large as they need.
-- The pictures are assets engineSeekerVs_<key>_red / _blue (Setup.VS_ART, next to the portraits' table; empty
-- until they are made); a Seeker without one keeps S380's portrait (lua/decks_ui.lua, lua/setup.lua).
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

-- AMENDED (the 24 pictures are uploaded and Setup.VS_ART is filled): a test that takes an entry out to cover the
-- portrait fallback puts the real one back afterwards (the values are never edited here)
local saved_art = {}

local function without_art(key)
    saved_art[key] = Setup.VS_ART[key]
    Setup.VS_ART[key] = nil
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    record()
    D.reset()
end)

after_each(function()
    for key, v in pairs(saved_art) do
        Setup.VS_ART[key] = v
    end
    saved_art = {}
    D.reset()
    _tts_mock.restore()
end)

describe("S387 T: the matchup title over the pictures (owner, third look)", function()
    -- AMENDED (owner, fourth look): no plate behind the names; a dark outline keeps them readable instead
    it(
        "T1. three parts, the vs on the centre line, outlined dark, no plate, declared after the wide pictures",
        function()
            local xml = D.get_xml()
            local art_at = xml:find('id="engineDecksVsArt_Blue"', 1, true)
            assert.is_nil(xml:find('id="engineDecksVsTitlePlate"', 1, true))
            local mid = xml:match('<Text id="engineDecksVsMid"[^>]*>')
            local red = xml:match('<Text id="engineDecksVsName_Red"[^>]*>')
            local blue = xml:match('<Text id="engineDecksVsName_Blue"[^>]*>')
            assert.are.equal("vs", attr(mid, "text"))
            for _, t in ipairs({ mid, red, blue }) do
                assert.are.equal("UpperCenter", attr(t, "rectAlignment"))
                assert.is_truthy(attr(t, "outline"):find("^#000000"))
                assert.is_truthy(attr(t, "outlineSize"))
                assert.is_true(xml:find(t, 1, true) > art_at)
            end
            assert.are.equal("0", attr(mid, "offsetXY"):match("^(%-?%d+)"))
            -- the names meet the vs from either side, mirrored
            local rx = tonumber(attr(red, "offsetXY"):match("^(%-?%d+)"))
            local bx = tonumber(attr(blue, "offsetXY"):match("^(%-?%d+)"))
            assert.are.equal(-rx, bx)
            assert.are.equal("MiddleRight", attr(red, "alignment"))
            assert.are.equal("MiddleLeft", attr(blue, "alignment"))
            local mw, rw = tonumber(attr(mid, "width")), tonumber(attr(red, "width"))
            assert.are.equal(-(mw / 2 + rw / 2), rx)
            -- no big VS letters
            assert.is_nil(xml:find('text="VS"', 1, true))
        end
    )

    it("T3. the full Seeker names (owner): GRIZA, LINGERING WOUND; every name fits its box on one line", function()
        D.show_loading("griza", "polinore")
        assert.are.equal("GRIZA, LINGERING WOUND", writes["engineDecksVsName_Red.text"])
        assert.are.equal("POLINORE, PRIME ARCHIVIST", writes["engineDecksVsName_Blue.text"])
        -- the boxes stay inside the 1500 px card, either side of the centred vs
        assert.is_true(D.VS_MID_W / 2 + D.VS_NAME_W <= D.PANEL_W / 2 - 10)
        for _, key in ipairs(Setup.seeker_keys()) do
            local name = D.vs_name(key)
            assert.are.equal(Setup.seeker_name(key):upper(), name)
            local font = D.vs_name_font(name)
            -- an upper-case bold character is at most about 0.7 em wide
            assert.is_true(#name * 0.7 * font <= D.VS_NAME_W, name .. " at " .. font)
            assert.is_true(font >= 18 and font <= 26, name)
        end
        assert.are.equal(tostring(D.vs_name_font("GRIZA, LINGERING WOUND")), writes["engineDecksVsName_Red.fontSize"])
    end)

    it(
        "T2. show_loading writes the names; the panel's own title steps aside while loading, back on the Decks",
        function()
            D.show_loading("sigrith", "auric")
            assert.are.equal("SIGRITH ANDRAVOS", writes["engineDecksVsName_Red.text"])
            assert.are.equal("AURIC EVENHAND", writes["engineDecksVsName_Blue.text"])
            assert.are.equal("false", writes["engineDecksTitle.active"])
            D.open({ red = "sigrith", blue = "auric" })
            assert.are.equal("true", writes["engineDecksTitle.active"])
        end
    )
end)

describe("S387 V: the wide matchup pictures", function()
    it("V1. no VS letters; one wide picture per side at full height, Red left, Blue right, declared hidden", function()
        local xml = D.get_xml()
        assert.is_nil(xml:find('id="engineDecksVsText"', 1, true))
        assert.is_nil(xml:find('text="VS"', 1, true))
        local red = xml:match('<Image id="engineDecksVsArt_Red"[^>]*>')
        local blue = xml:match('<Image id="engineDecksVsArt_Blue"[^>]*>')
        assert.are.equal("MiddleLeft", attr(red, "rectAlignment"))
        assert.are.equal("MiddleRight", attr(blue, "rectAlignment"))
        for _, tag in ipairs({ red, blue }) do
            assert.are.equal("false", attr(tag, "active"))
            assert.are.equal("false", attr(tag, "raycastTarget"))
            assert.are.equal(tostring(D.VS_ART_W), attr(tag, "width"))
            assert.are.equal(tostring(D.PANEL_H), attr(tag, "height"))
            assert.are.equal("0 0", attr(tag, "offsetXY"))
        end
        -- past the middle, so the two fades overlap and blend
        assert.is_true(D.VS_ART_W > D.PANEL_W / 2)
    end)

    it(
        "V2. the plate: after the pictures, before the bar, dark and see-through, covering bar, line and Start",
        function()
            local xml = D.get_xml()
            local plate_at = xml:find('<Panel id="engineDecksLoadPlate"', 1, true)
            assert.is_truthy(plate_at)
            assert.is_true(xml:find('id="engineDecksVsArt_Blue"', 1, true) < plate_at)
            assert.is_true(xml:find('id="engineDecksVsImg_Blue"', 1, true) < plate_at)
            assert.is_true(plate_at < xml:find('<ProgressBar id="engineDecksLoadBar"', 1, true))
            local tag = xml:match('<Panel id="engineDecksLoadPlate"[^>]*>')
            -- AMENDED (owner, fourth look): a faint tint, not a dark plate; the lines on it outlined dark
            assert.are.equal("#1410125F", attr(tag, "color"))
            for _, id in ipairs({ "engineDecksLoadHint", "engineDecksStartNote" }) do
                local t = xml:match('<Text id="' .. id .. '"[^>]*>')
                assert.is_truthy(attr(t, "outline"):find("^#000000"), id)
                assert.is_truthy(attr(t, "outlineSize"), id)
            end
            local top = tonumber(attr(tag, "offsetXY"):match("%-(%d+)$"))
            local h, w = tonumber(attr(tag, "height")), tonumber(attr(tag, "width"))
            -- the bar starts at 330 and the Start note ends at 538 (both UpperCenter in the same panel)
            assert.is_true(top <= 330 and top + h >= 538)
            assert.is_true(w >= 620 and w <= D.PANEL_W / 2)
        end
    )

    -- AMENDED (VS_ART filled): every Seeker has both pictures; taking one out leaves no asset and no picture
    it("V3. the asset table: every Seeker's two URLs are two registered assets; a missing one is none", function()
        local got = {}
        for _, a in ipairs(Setup.faction_assets()) do
            got[a.name] = a.url
        end
        for _, key in ipairs(Setup.seeker_keys()) do
            for _, side in ipairs({ "red", "blue" }) do
                local url = Setup.VS_ART[key] and Setup.VS_ART[key][side]
                assert.is_truthy(url, key .. " " .. side)
                assert.are.equal(
                    "https://steamusercontent-a.akamaihd.net/ugc/" .. url,
                    got["engineSeekerVs_" .. key .. "_" .. side]
                )
                assert.are.equal("engineSeekerVs_" .. key .. "_" .. side, D.vs_art(key, side))
            end
        end
        without_art("auric")
        assert.is_nil(D.vs_art("auric", "red"))
    end)

    it("V4. a side with its picture shows it (not the portrait); a side without keeps the portrait", function()
        -- AMENDED (VS_ART filled): Auric's entry taken out to cover the fallback
        without_art("auric")
        D.show_loading("griza", "auric")
        assert.are.equal("engineSeekerVs_griza_red", writes["engineDecksVsArt_Red.image"])
        assert.are.equal("true", writes["engineDecksVsArt_Red.active"])
        assert.are.equal("false", writes["engineDecksVsImg_Red.active"])
        assert.are.equal("false", writes["engineDecksVsArt_Blue.active"])
        assert.are.equal("true", writes["engineDecksVsImg_Blue.active"])
        assert.are.equal("engineSeekerPortrait_auric", writes["engineDecksVsImg_Blue.image"])
        -- Griza on Blue's side takes the blue picture
        record()
        D.show_loading("auric", "griza")
        assert.are.equal("engineSeekerVs_griza_blue", writes["engineDecksVsArt_Blue.image"])
    end)
end)
