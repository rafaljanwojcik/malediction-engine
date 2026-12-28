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

before_each(function()
    _tts_mock.snapshot()
    State.init()
    record()
    D.reset()
end)

after_each(function()
    Setup.VS_ART.griza = nil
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

    it("V3. the asset table: empty now; a Seeker's two URLs become two registered assets", function()
        assert.are.same({}, Setup.VS_ART)
        Setup.VS_ART.griza = { red = "111/AAA/", blue = "222/BBB/" }
        local got = {}
        for _, a in ipairs(Setup.faction_assets()) do
            got[a.name] = a.url
        end
        assert.are.equal("https://steamusercontent-a.akamaihd.net/ugc/111/AAA/", got.engineSeekerVs_griza_red)
        assert.are.equal("https://steamusercontent-a.akamaihd.net/ugc/222/BBB/", got.engineSeekerVs_griza_blue)
        assert.are.equal("engineSeekerVs_griza_red", D.vs_art("griza", "red"))
        assert.is_nil(D.vs_art("auric", "red"))
    end)

    it("V4. a side with its picture shows it (not the portrait); a side without keeps the portrait", function()
        Setup.VS_ART.griza = { red = "111/AAA/", blue = "222/BBB/" }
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
