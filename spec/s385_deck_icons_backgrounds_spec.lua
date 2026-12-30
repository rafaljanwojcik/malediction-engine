-- S385 (owner, 2026-12-28, items 6 to 9 of the recordings review): the deck source icons show pictures (Official:
-- the Malediction mark cut from the mod's own Logo; Custom: the Seeker panel's spun logo, its vortex, in the half's
-- colour; Malediction Stats: its stand-in letters until D.MSTATS_LOGO_URL is filled in); the Decks halves and the
-- Deck Workshop's two deck columns get the SELECT YOUR SEEKERS panel's per-side background; the Deck Analyser is
-- called the Deck Workshop wherever a player reads it (lua/decks_ui.lua, lua/analyser_ui.lua).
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

local function r(v)
    return math.floor(v + 0.5)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    record()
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

describe("S385 I: the deck source icons", function()
    it("I1. Official: the Malediction mark cut out of the mod's Logo picture, in the icon's window", function()
        assert.are.equal(
            "https://steamusercontent-a.akamaihd.net/ugc/16422647194032421/A568010D6F1209DDDA356917887B41EB25FB5D24/",
            D.ART.logo.image
        )
        D.open({ red = "sigrith", blue = "thundersteps" })
        local win = D.ICON_WIN.engineDecks
        local c = D.ICONS.official.crop
        local k = win / c.span
        assert.are.equal(D.ART.logo.image, writes["engineDecksIconImg_Red_1.image"])
        assert.are.equal("true", writes["engineDecksIconImg_Red_1.active"])
        assert.are.equal("false", writes["engineDecksIconGlyph_Red_1.active"])
        assert.are.equal(tostring(r(1920 * k)), writes["engineDecksIconImg_Red_1.width"])
        assert.are.equal(tostring(r(1080 * k)), writes["engineDecksIconImg_Red_1.height"])
        assert.are.equal(
            string.format("%d %d", r(win / 2 - c.cx * k), r(c.cy * k - win / 2)),
            writes["engineDecksIconImg_Red_1.offsetXY"]
        )
    end)

    it("I2. Custom: the Seeker panel's spun logo, Red's vortex in Red's half and Blue's in Blue's", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        -- AMENDED S394: Custom is the fourth icon (Top ranked third)
        assert.are.equal("engineSeekerPanelArt", writes["engineDecksIconImg_Red_4.image"])
        assert.are.equal("engineSeekerPanelArt", writes["engineDecksIconImg_Blue_4.image"])
        local win, c = D.ICON_WIN.engineDecks, D.ICONS.custom.crop
        local k = win / c.span
        assert.are.equal(
            string.format("%d %d", r(win / 2 - c.red[1] * k), r(c.red[2] * k - win / 2)),
            writes["engineDecksIconImg_Red_4.offsetXY"]
        )
        assert.are.equal(
            string.format("%d %d", r(win / 2 - c.blue[1] * k), r(c.blue[2] * k - win / 2)),
            writes["engineDecksIconImg_Blue_4.offsetXY"]
        )
    end)

    it(
        -- AMENDED 2026-12-28 (owner allowed the logo): the constant is filled in, so the icon shows the logo whole
        "I3. Malediction Stats: its logo, shown whole (its letters only if the one logo constant were empty)",
        function()
            assert.are.equal("engineMenu_mstats", D.MSTATS_LOGO_URL)
            D.open({ red = "thundersteps", blue = "sigrith" })
            assert.are.equal(D.MSTATS_LOGO_URL, writes["engineDecksIconImg_Red_2.image"])
            assert.are.equal("true", writes["engineDecksIconImg_Red_2.active"])
            assert.are.equal("false", writes["engineDecksIconGlyph_Red_2.active"])
            -- AMENDED S394: an asset name shows only when it is a registered asset (D.image_known)
            assert.are.same(
                { image = "engineMenu_mstats", w = "46", h = "46", offset = "0 0" },
                D.icon_picture({ image = "engineMenu_mstats" }, "red", 46)
            )
            assert.is_nil(D.icon_picture({ image = "x" }, "red", 46))
            assert.is_nil(D.icon_picture({ glyph = "MS" }, "red", 46))
            local pic = D.icon_picture({ image = "https://example.invalid/ms.png" }, "red", 46)
            assert.are.same({ image = "https://example.invalid/ms.png", w = "46", h = "46", offset = "0 0" }, pic)
        end
    )

    it("I4. the icon windows: the picture sits in a Mask of the ring less 14, as D.ICON_WIN says", function()
        local dx = D.get_xml()
        -- AMENDED S388: the Decks window follows the larger ring (D.ICON_SIZE - 14; was a fixed 46)
        local win = D.ICON_WIN.engineDecks
        assert.are.equal(D.ICON_SIZE - 14, win)
        assert.is_truthy(
            dx:find(
                '<Mask raycastTarget="false" rectAlignment="MiddleCenter" width="'
                    .. win
                    .. '" height="'
                    .. win
                    .. '"'
                    .. ' color="#FFFFFF" showMaskGraphic="false">\n<Image id="engineDecksIconImg_Red_1"',
                1,
                true
            )
        )
        local ax = A.get_xml()
        -- AMENDED 2026-12-28 (owner): your column has no icons any more (S391): the counter's Official icon instead
        assert.is_truthy(
            ax:find(
                '<Mask raycastTarget="false" rectAlignment="MiddleCenter" width="38" height="38"'
                    .. ' color="#FFFFFF" showMaskGraphic="false">\n<Image id="engineAnalyserIconImg_Counter_3"',
                1,
                true
            )
        )
    end)

    -- AMENDED 2026-12-28 (owner): your column has no deck icons any more (only your own deck, by its link: S391);
    -- the counter's Official keeps the mark, faded until your deck is loaded
    -- AMENDED S400: the counter column's slot 3 is Top ranked now (S395: Built counter / Malediction Stats / Top
    -- ranked; no Official icon). Its picture is not registered yet (no MENU_ART "ranked"), so it draws its "#1"
    -- glyph, greyed until your deck is loaded; slot 2 keeps the Malediction Stats logo, faded.
    it("I5. the Workshop's icons too: the counter's Top ranked draws its glyph, Malediction Stats its logo", function()
        A.open("Red")
        assert.is_nil(writes["engineAnalyserIconImg_Mine_1.image"])
        -- AMENDED 2026-12-29: the Top ranked picture is registered now (MENU_ART "ranked"), so slot 3 shows it, faded
        -- AMENDED (owner, 2026-12-29): slot 3 is the malediction.gg mark (the list's source), not the Top ranked art
        assert.are.equal("engineMenu_badge_mgg", writes["engineAnalyserIconImg_Counter_3.image"])
        assert.are.equal("#FFFFFF55", writes["engineAnalyserIconImg_Counter_3.color"])
        assert.are.equal("false", writes["engineAnalyserIconGlyph_Counter_3.active"])
        assert.are.equal("engineMenu_mstats", writes["engineAnalyserIconImg_Counter_2.image"])
        assert.are.equal("#FFFFFF55", writes["engineAnalyserIconImg_Counter_2.color"])
    end)
end)

describe("S385 B: the Seeker panel's per-side background", function()
    local function arts(xml)
        local out = {}
        for tag in xml:gmatch('<Image raycastTarget="false" image="engineSeekerPanelArt"[^>]*>') do
            out[#out + 1] = tag
        end
        return out
    end

    -- AMENDED (owner, third look): the vortex is centred on the section, not hung at its outer edge. The picture
    -- keeps its proportions, is scaled up until it covers the whole section with the vortex at the centre (it
    -- overflows and is cut by the Mask), and its offset puts the vortex's measured centre on the section's centre.
    local CENTRE = { red = { 148, 218 }, blue = { 1543, 223 } }
    local function check_art(tag, side, w, h)
        local aw, ah = tonumber(attr(tag, "width")), tonumber(attr(tag, "height"))
        -- not stretched: the picture's own proportions (1696 x 440)
        assert.is_true(math.abs(aw / ah - 1696 / 440) < 0.01, side)
        local x, y = attr(tag, "offsetXY"):match("^(%-?%d+) (%-?%d+)$")
        x, y = tonumber(x), tonumber(y)
        local k = aw / 1696
        -- the vortex's centre on the section's centre (UpperLeft: x right, y up)
        assert.is_true(math.abs(x + CENTRE[side][1] * k - w / 2) <= 1, side .. " x")
        assert.is_true(math.abs(-y + CENTRE[side][2] * k - h / 2) <= 1, side .. " y")
        -- the whole section covered, nothing of the plain fill showing
        assert.is_true(x <= 0 and x + aw >= w, side .. " width")
        assert.is_true(-y <= 0 and -y + ah >= h, side .. " height")
        -- the same numbers as the geometry function the XML is written from
        local g = D.section_art_geom(side, w, h)
        assert.are.same({ x, y, aw, ah }, { g.x, g.y, g.w, g.h })
    end

    it("B0. the computed offsets for the four sections (Decks halves 718 x 750, Workshop columns 458 x 750)", function()
        local function geo(side, w, h)
            local g = D.section_art_geom(side, w, h)
            return { g.x, g.y, g.w, g.h }
        end
        local rd = geo("red", 718, 750)
        local bl = geo("blue", 718, 750)
        -- Red's vortex is 148 px from the picture's edge: the scale is set by covering half the width (359 / 148)
        assert.are.equal(math.floor(1696 * 359 / 148 + 0.5), rd[3])
        assert.are.equal(math.floor(1696 * 359 / 153 + 0.5), bl[3])
        local m = geo("red", 458, 750)
        -- a narrow column: the height decides (375 / 218)
        assert.is_true(math.abs(m[4] - 440 * 375 / 218) <= 1)
    end)

    it(
        "B1. each Decks half: its side's vortex under a plate, Red's from the left edge, Blue's from the right",
        function()
            local xml = D.get_xml()
            local list = arts(xml)
            assert.are.equal(2, #list)
            check_art(list[1], "red", D.HALF_W - 2, D.HALF_H - 2)
            check_art(list[2], "blue", D.HALF_W - 2, D.HALF_H - 2)
            assert.is_truthy(xml:find('color="' .. D.COLOR.plate .. '"', 1, true))
            -- each inside its own half
            local red_at = xml:find('<Panel id="engineDecksHalf_Red"', 1, true)
            local blue_at = xml:find('<Panel id="engineDecksHalf_Blue"', 1, true)
            local first = xml:find(list[1], 1, true)
            local second = xml:find(list[2], first + 1, true)
            assert.is_true(red_at < first and first < blue_at and blue_at < second)
        end
    )

    it("B2. the Workshop: your column red, the counter's blue, the analysis column plain", function()
        local xml = A.get_xml()
        local list = arts(xml)
        assert.are.equal(2, #list)
        check_art(list[1], "red", A.COL_W.mine - 2, A.COL_H - 2)
        check_art(list[2], "blue", A.COL_W.counter - 2, A.COL_H - 2)
        local mid = xml:find('<Panel id="engineAnalyserCol_Mid"', 1, true)
        local counter = xml:find('<Panel id="engineAnalyserCol_Counter"', 1, true)
        assert.is_nil(xml:sub(mid, counter - 1):find("engineSeekerPanelArt", 1, true))
    end)
end)

describe("S385 R: the Deck Workshop", function()
    it("R1. the screen's player-facing texts say Workshop, never Analyser", function()
        local xml = A.get_xml()
        assert.are.equal("DECK WORKSHOP", attr(xml:match('<Text id="engineAnalyserTitle"[^>]*>'), "text"))
        assert.are.equal("Back to workshop", attr(xml:match('<Button id="engineAnalyserWaitBack"[^>]*>'), "text"))
        for text in xml:gmatch(' text="([^"]*)"') do
            assert.is_nil(text:lower():find("analyser", 1, true), text)
        end
    end)
end)
