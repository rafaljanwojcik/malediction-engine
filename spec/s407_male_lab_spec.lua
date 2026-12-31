-- S407 (owner's decision, 2026-12-29): the Decks screen's deck options are Box deck / Malediction Stats / Male Lab /
-- Custom (a bot half: no Custom). Male Lab is the owner's channel; its option is "our pick": the best community deck
-- per Seeker (scripts/agent_bridge/malelab_decks.json, emitted by scripts/gen_deck_lists.py as `malelab`), and it
-- takes the place of Top ranked. The Hard opponent's styles are Base, Strategist (Male Lab) and Strategist (Malediction
-- Stats), each a round icon with its picture above a two-line label; the box-deck Strategist and Top ranked styles
-- leave the menu. Every deck and style icon carries a hover popup (its tooltip) that says what it is.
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
require("deck_build")
require("loading")
require("ui")
require("setup")
require("decks_ui")
require("analyser_ui")
require("setup_compat")
require("flow")
require("main")

local D = DecksUI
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
-- the Seekers whose Male Lab pick is their first Malediction Stats list (the others: their top-ranked list)
local FROM_MSTATS = { thundersteps = true, nartak = true, morrida = true, polinore = true, jonru = true, griza = true }

local writes, sent, unpacked

-- AMENDED (owner's looks at the live captures, 2026-12-29): Malediction Stats before Male Lab everywhere (theirs is
-- the original, ours is built on it); no description line and no popup on the icons: every half shows a row of small
-- credit BADGES under its icon row for the chosen icon, in groups ("Deck", "Advice", "Tuned", "Play style"), each
-- badge with a short hover text above it (declared in the XML: a tooltip written at run time never shows); which
-- badges show follows the generated data (lua/data/deck_lists.lua `from`, `malelab_advice_keys`)
local TIPS = {
    deck_box = "Deck: the official box deck",
    deck_mstats = "Deck: a Malediction Stats list",
    deck_mgg = "Deck: a top-ranked list from malediction.gg",
    deck_custom = "Deck: your own list",
    advice_mstats = "Advice: Malediction Stats guides",
    advice_sotm = "Advice: Seekers of the Malediction videos",
    tuned_malelab = "Recommended by Male Lab", -- AMENDED 2026-12-30 (owner: recommend, do not claim the deck)
    style_base = "Play style: Base - plays from the board",
    style_strategist = "Play style: Strategist - plans before the game and keeps notes",
}

---The badges a half shows for an icon, in row order, built here from the generated data alone.
local function want_badges(key, icon)
    local e = DECK_LISTS[key]
    local mk = (e.malelab[1].from == "ranked") and "deck_mgg" or "deck_mstats"
    if icon == "official" then
        return { "deck_box" }
    elseif icon == "mstats" then
        return { "deck_mstats" }
    elseif icon == "malelab" then
        return { mk, "tuned_malelab" }
    elseif icon == "custom" then
        return { "deck_custom" }
    elseif icon == "style_official" then
        return { "deck_box", "style_base" }
    elseif icon == "style_mstats" then
        return { "deck_mstats", "advice_mstats", "style_strategist" }
    end
    local out = { mk }
    for _, c in ipairs(e.malelab_advice_keys) do
        out[#out + 1] = "advice_" .. c
    end
    out[#out + 1] = "tuned_malelab"
    out[#out + 1] = "style_strategist"
    return out
end

---The badges a half shows now (active), in row order (by their x), read from the writes.
local function shown(cap)
    local got = {}
    for _, g in ipairs(D.BADGE_GROUPS) do
        for _, k in ipairs(D.BADGES[g]) do
            local id = "engineDecksBadge_" .. cap .. "_" .. g .. "_" .. k
            if writes[id .. ".active"] == "true" then
                got[#got + 1] = { g .. "_" .. k, tonumber(writes[id .. ".offsetXY"]:match("^(%-?%d+)")) }
            end
        end
    end
    table.sort(got, function(a, b)
        return a[2] < b[2]
    end)
    local out = {}
    for i, x in ipairs(got) do
        out[i] = x[1]
    end
    return out
end

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

local function tag_of(xml, kind, id)
    return xml:match("<" .. kind .. ' id="' .. id .. '"[^>]*>')
end

local function same(a, b)
    for k, v in pairs(a) do
        if b[k] ~= v then
            return false
        end
    end
    for k in pairs(b) do
        if a[k] == nil then
            return false
        end
    end
    return true
end

local function total(cards)
    local n = 0
    for _, c in pairs(cards) do
        n = n + c
    end
    return n
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    record()
    _G.printToAll = function() end
    unpacked = {}
    Setup.unpack_deck_box = function(guid, color, on_complete, _, opts)
        unpacked[#unpacked + 1] = { guid = guid, color = color, opts = opts, done = on_complete }
    end
    Setup.lay_out_imported_standees = function(_, on_done)
        if on_done then
            on_done({})
        end
        return {}
    end
    sent = {}
    rawset(_G, "AgentLink", {
        on_hard_style_ready = function(style, seeker, deck)
            sent[#sent + 1] = { style = style, seeker = seeker, deck = deck }
            return true
        end,
    })
    rawset(_G, "Lesson", nil)
    rawset(_G, "Tutorial", nil)
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    D.reset()
    record()
end)

after_each(function()
    D.reset()
    rawset(_G, "AgentLink", nil)
    _tts_mock.restore()
end)

describe("S407 L: the Male Lab lists (lua/data/deck_lists.lua)", function()
    it("L1. every Seeker has one Male Lab list: a name, a title, a source credit and a legal deck size", function()
        for _, key in ipairs(KEYS) do
            local m = DECK_LISTS[key].malelab
            assert.are.equal(1, #m, key)
            local l = m[1]
            assert.is_truthy(l.name ~= nil and l.name ~= "", key)
            assert.is_truthy(l.title ~= nil and l.title ~= "", key)
            assert.is_truthy(l.source ~= nil and l.source ~= "", key)
            assert.is_true(total(l.cards) >= 30 and total(l.cards) <= 50, key)
        end
    end)

    it("L2. the pick is the first Malediction Stats list where there is one, else the top-ranked list", function()
        for _, key in ipairs(KEYS) do
            local l = DECK_LISTS[key].malelab[1]
            if FROM_MSTATS[key] then
                assert.are.equal("mstats", l.from, key)
                assert.are.equal(DECK_LISTS[key].community[1].name, l.name, key)
                assert.is_true(same(DECK_LISTS[key].community[1].cards, l.cards), key)
                assert.are.equal(DECK_LISTS[key].community[1].source, l.source, key)
            else
                assert.are.equal("ranked", l.from, key)
                assert.are.equal(DECK_LISTS[key].ranked[1].name, l.name, key)
                assert.are.equal(DECK_LISTS[key].ranked[1].title, l.title, key)
                assert.is_true(same(DECK_LISTS[key].ranked[1].cards, l.cards), key)
                assert.are.equal(DECK_LISTS[key].ranked[1].source, l.source, key)
            end
        end
    end)

    it("L3. DeckBuild.lists_for gives it as a fresh view of kind malelab (the ranked views stay)", function()
        local lists = DeckBuild.lists_for("sigrith")
        local v = lists.malelab[1]
        assert.are.equal("malelab", v.kind)
        assert.are.equal(DECK_LISTS.sigrith.malelab[1].name, v.name)
        assert.are.equal(DECK_LISTS.sigrith.malelab[1].title, v.title)
        local name = next(v.cards)
        v.cards[name] = 99
        assert.are_not.equal(99, DECK_LISTS.sigrith.malelab[1].cards[name])
        assert.are.equal("ranked", lists.ranked[1].kind)
    end)
end)

describe("S407 I: the deck icons", function()
    it("I1. the orders: Official Box Deck / Malediction Stats / Male Lab pick / Custom; a bot no Custom", function()
        assert.are.same({ "official", "mstats", "malelab", "custom" }, D.ROLE_ICONS.human)
        assert.are.same({ "official", "mstats", "malelab" }, D.ROLE_ICONS.bot)
        assert.are.equal("Official Box Deck", D.ICONS.official.line1)
        assert.are.equal("", D.ICONS.official.line2)
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended", D.ICONS.malelab.line1)
        assert.are.equal("engineMenu_malelab", D.ICONS.malelab.image)
    end)

    it("I2. the Male Lab picture is a registered Steam Cloud asset (Top ranked stays for the Workshop)", function()
        local found = {}
        for _, a in ipairs(Setup.faction_assets()) do
            found[a.name] = a.url
        end
        assert.are.equal(
            "https://steamusercontent-a.akamaihd.net/ugc/15148977964871933637/"
                .. "DD23578BFBEEBC9C4E45E6A6F09742ACEBF233CB/",
            found.engineMenu_malelab
        )
        assert.is_truthy(found.engineMenu_ranked)
    end)

    it("I3. no popup on the icons, no description line; nothing writes a tooltip", function()
        local xml = D.get_xml()
        for tag in xml:gmatch('<Button id="engineDecksIcon[^"]*"[^>]*>') do
            assert.is_nil(tag:find("tooltip", 1, true), tag)
        end
        assert.is_nil(xml:find('id="engineDecksStyleDesc_', 1, true))
        for key, icon in pairs(D.ICONS) do
            assert.is_nil(icon.tip, key)
            assert.is_nil(icon.desc, key)
        end
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        D.open({ red = "sigrith", blue = "thundersteps" })
        for k in pairs(writes) do
            assert.is_nil(k:find("%.tooltip$"), k)
        end
    end)

    it("I4. a human half: the chosen icon's badges; a ranked-based pick (Sigrith) credits malediction.gg", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("true", writes["engineDecksBadges_Red.active"])
        -- AMENDED S407: a half opens on the recommended option (Sigrith: the Male Lab pick); the box deck is picked
        -- first, so the pick below is a change
        assert.are.same({ "deck_mgg", "tuned_malelab" }, shown("Red"))
        assert.is_true(D.click_icon("red", 1, "Red"))
        assert.are.same(want_badges("sigrith", "official"), shown("Red"))
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended\ntop-ranked list", writes["engineDecksIconLabel_Red_3.text"])
        assert.is_true(D.click_icon("red", 3, "Red"))
        local ml = DECK_LISTS.sigrith.malelab[1]
        local c = D.choice_of("red")
        assert.are.same({ "malelab", ml.name }, { c.kind, c.name })
        assert.is_true(same(ml.cards, c.cards))
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Red_3.color"])
        -- the list's own title and author stay on the half's source line
        assert.are.equal(D.source_line(ml.source), writes["engineDecksHint_Red.text"])
        assert.are.same({ "deck_mgg", "tuned_malelab" }, shown("Red"))
        assert.are.equal("Official Box Deck\n", writes["engineDecksIconLabel_Red_1.text"])
        assert.are.equal("Malediction Stats\nno list yet", writes["engineDecksIconLabel_Red_2.text"])
        -- Custom: the link row takes the badge row's place
        assert.is_true(D.click_icon("red", 4, "Red"))
        assert.are.equal("false", writes["engineDecksBadges_Red.active"])
        assert.are.equal("true", writes["engineDecksCustom_Red.active"])
        -- Malediction Stats (Thundersteps' half)
        assert.is_true(D.click_icon("blue", 2, "Blue"))
        assert.are.same({ "deck_mstats" }, shown("Blue"))
    end)

    it("I5. a pick that is the Malediction Stats list: greyed on human and bot halves, by its cards", function()
        State.bot_players = { player2 = true }
        D.open({ red = "griza", blue = "griza" })
        for _, side in ipairs({ "red", "blue" }) do
            local cap = D.CAPS[side]
            assert.is_false(D.icon_available(D.sides[side], "malelab"), side)
            assert.is_false(D.click_icon(side, 3, "Red"), side)
            -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
            assert.are.equal("Recommended\nsame as Stats list", writes["engineDecksIconLabel_" .. cap .. "_3.text"])
            assert.are.equal(D.COLOR.dim, writes["engineDecksIconLabel_" .. cap .. "_3.color"])
        end
        -- one card of our tuning changed: offered again, with its credit line
        local m = DECK_LISTS.griza.malelab[1]
        local name = next(m.cards)
        local was = m.cards[name]
        m.cards[name] = (was == 1) and 2 or (was - 1)
        D.reset()
        record()
        D.open({ red = "griza", blue = "thundersteps" })
        m.cards[name] = was
        assert.is_true(D.icon_available(D.sides.red, "malelab"))
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended\nMalediction Stats list", writes["engineDecksIconLabel_Red_3.text"])
        assert.is_true(D.click_icon("red", 3, "Red"))
        assert.are.same({ "deck_mstats", "tuned_malelab" }, shown("Red"))
    end)

    it("I6. an older caller asking for ranked gets the Male Lab pick, quietly", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_true(D.choose("red", "ranked"))
        assert.are.equal("malelab", D.choice_of("red").kind)
        assert.are.equal("malelab", D.sides.red.choice)
    end)

    it("I7. a bot half: three icons, its badges under them, Male Lab third", function()
        State.bot_players = { player2 = true }
        D.open({ red = "sigrith", blue = "vorendal" })
        assert.are.equal("false", writes["engineDecksIconRing_Blue_4.active"])
        assert.are.equal("true", writes["engineDecksBadges_Blue.active"])
        -- AMENDED S407: a half opens on the recommended option (Vorendal: the Male Lab pick); the box deck is picked
        -- first, so the pick below is a change
        assert.are.same(want_badges("vorendal", "malelab"), shown("Blue"))
        assert.is_true(D.click_icon("blue", 1, "Red"))
        assert.are.same({ "deck_box" }, shown("Blue"))
        assert.is_true(D.click_icon("blue", 3, "Red"))
        assert.are.equal("malelab", D.choice_of("blue").kind)
        assert.are.same(want_badges("vorendal", "malelab"), shown("Blue"))
    end)

    it("I8. every label line of every icon fits its label box (0.5 em a character)", function()
        local xml = D.get_xml()
        local tag = tag_of(xml, "Text", "engineDecksIconLabel_Red_1")
        local w, fs = tonumber(attr(tag, "width")), tonumber(attr(tag, "fontSize"))
        local lines = {}
        for key, icon in pairs(D.ICONS) do
            for _, f in ipairs({ "line1", "line2", "off_line2", "same_line2" }) do
                if icon[f] then
                    lines[#lines + 1] = { key .. "." .. f, icon[f] }
                end
            end
        end
        for from, text in pairs(D.MALELAB_LINE2) do
            lines[#lines + 1] = { "MALELAB_LINE2." .. from, text }
        end
        for _, l in ipairs(lines) do
            assert.is_true(#l[2] * 0.5 * fs <= w, l[1] .. ": " .. l[2])
        end
    end)
end)

describe("S407 R: the badge row", function()
    it("R1. declared per half: a word per group, a badge per (group, badge) with its fixed hover text above", function()
        local xml = D.get_xml()
        for _, cap in ipairs({ "Red", "Blue" }) do
            local row = tag_of(xml, "Panel", "engineDecksBadges_" .. cap)
            assert.are.equal("false", attr(row, "active"))
            local y = tonumber(attr(row, "offsetXY"):match("%-(%d+)$"))
            assert.is_true(y >= D.LABEL_Y + D.LABEL_H, "under the labels")
            assert.is_true(y + D.BADGE_SIZE <= D.COUNT_Y, "above the count line")
            assert.are.equal(36, D.BADGE_SIZE)
            for _, g in ipairs(D.BADGE_GROUPS) do
                local word = tag_of(xml, "Text", "engineDecksBadgeWord_" .. cap .. "_" .. g)
                assert.are.equal(D.BADGE_WORD[g], attr(word, "text"))
                for _, k in ipairs(D.BADGES[g]) do
                    local b = tag_of(xml, "Panel", "engineDecksBadge_" .. cap .. "_" .. g .. "_" .. k)
                    assert.are.equal(TIPS[g .. "_" .. k], attr(b, "tooltip"), g .. "_" .. k)
                    assert.are.equal("Above", attr(b, "tooltipPosition"))
                    assert.are.equal("false", attr(b, "active"))
                end
            end
        end
        -- one line each, ASCII (a tooltip has no width or wrap)
        for k, tip in pairs(TIPS) do
            assert.is_nil(tip:find("[^ -~]"), k)
            assert.is_true(#tip <= 64, k)
        end
        -- (round 6) the count line 8 px under the row
        assert.are.equal(D.BADGE_Y + D.BADGE_SIZE + 8, D.COUNT_Y)
    end)

    it("R2. a row is centred, its groups in order, a word before each group's badges", function()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        D.open({ red = "sigrith", blue = "vorendal" })
        assert.is_true(D.click_icon("blue", 3, "Red"))
        -- AMENDED S419 (owner, 2026-12-30): the Hard half's style has its own icons: its badge row has no Play style
        -- group (the Male Lab pick with the Strategist: deck, advice, tuned)
        local want = want_badges("vorendal", "style_malelab")
        table.remove(want)
        assert.are.same(want, shown("Blue"))
        local lo, hi = math.huge, -math.huge
        for _, g in ipairs({ "deck", "advice", "tuned" }) do
            local wx = tonumber(writes["engineDecksBadgeWord_Blue_" .. g .. ".offsetXY"]:match("^(%-?%d+)"))
            assert.are.equal("true", writes["engineDecksBadgeWord_Blue_" .. g .. ".active"])
            lo = math.min(lo, wx)
            for _, k in ipairs(D.BADGES[g]) do
                local id = "engineDecksBadge_Blue_" .. g .. "_" .. k
                if writes[id .. ".active"] == "true" then
                    local bx = tonumber(writes[id .. ".offsetXY"]:match("^(%-?%d+)"))
                    assert.is_true(bx > wx, g .. " word before its badge")
                    hi = math.max(hi, bx + D.BADGE_SIZE)
                end
            end
        end
        assert.is_true(math.abs((lo + hi) / 2 - D.HALF_W / 2) <= 1, "the row is not centred")
        -- a group with no badge has no word
        D.click_icon("blue", 1, "Red")
        assert.are.equal("false", writes["engineDecksBadgeWord_Blue_advice.active"])
        assert.are.equal("false", writes["engineDecksBadgeWord_Blue_tuned.active"])
    end)

    it("R3. a badge shows its picture once uploaded, its letters until then", function()
        local xml = D.get_xml()
        for _, g in ipairs(D.BADGE_GROUPS) do
            for _, k in ipairs(D.BADGES[g]) do
                local img = tag_of(xml, "Image", "engineDecksBadgeImg_Red_" .. g .. "_" .. k)
                local glyph = tag_of(xml, "Text", "engineDecksBadgeGlyph_Red_" .. g .. "_" .. k)
                if D.image_known("engineMenu_badge_" .. k) then
                    assert.are.equal("engineMenu_badge_" .. k, attr(img, "image"))
                    assert.is_nil(glyph)
                else
                    assert.is_nil(img)
                    assert.are.equal(D.BADGE_GLYPH[k], attr(glyph, "text"))
                end
            end
        end
    end)
end)

describe("S407 V: the vertical bands of a half (owner, 2026-12-29: they overlapped live)", function()
    it(
        "V1. labels, then 10 px, the badge row, 8 px, the count line, the wall; on human, bot and Hard halves",
        function()
            local xml = D.get_xml()
            for _, roles in ipairs({ {}, { player2 = true } }) do
                for _, remote in ipairs({ false, true }) do
                    State.bot_players = roles
                    State.remote_players = remote and roles or {}
                    D.reset()
                    record()
                    D.open({ red = "sigrith", blue = "vorendal" })
                    for _, cap in ipairs({ "Red", "Blue" }) do
                        local label = tag_of(xml, "Text", "engineDecksIconLabel_" .. cap .. "_1")
                        local ly = tonumber(attr(label, "offsetXY"):match("%-(%d+)$"))
                        local lbottom = ly + tonumber(attr(label, "height"))
                        -- two lines at the label's font need about 2.9 em live (two 15 px lines end ~44 px down)
                        assert.is_true(
                            tonumber(attr(label, "height")) >= math.ceil(2.9 * tonumber(attr(label, "fontSize")))
                        )
                        local row = tag_of(xml, "Panel", "engineDecksBadges_" .. cap)
                        local ry = tonumber(attr(row, "offsetXY"):match("%-(%d+)$"))
                        local rbottom = ry + tonumber(attr(row, "height"))
                        local count = tag_of(xml, "Text", "engineDecksCount_" .. cap)
                        local cy = tonumber(attr(count, "offsetXY"):match("%-(%d+)$"))
                        local cbottom = cy + tonumber(attr(count, "height"))
                        assert.is_true(lbottom + 10 <= ry, cap .. ": labels and badges")
                        assert.is_true(rbottom + 8 <= cy, cap .. ": badges and count line")
                        assert.is_true(cbottom <= D.WALL_Y, cap .. ": count line and wall")
                        -- the custom link row sits in the badge row's band
                        local link = tag_of(xml, "Panel", "engineDecksCustom_" .. cap)
                        local ky = tonumber(attr(link, "offsetXY"):match("%-(%d+)$"))
                        assert.is_true(ky >= ry and ky + tonumber(attr(link, "height")) <= rbottom, cap .. ": link row")
                        -- the painted wall's first card starts at the wall's top
                        local first = writes["engineDecksCard_" .. cap .. "_1.offsetXY"]
                        assert.are.equal(D.WALL_Y, tonumber(first:match("%-(%d+)$")), cap)
                    end
                end
            end
            -- the wall keeps its bottom (READY stays at 708) and shows whole rows of the largest deck (4 rows of 8)
            assert.are.equal(704, D.WALL_BOTTOM)
            local sz = D.card_size_for(D.SLOTS)
            assert.are.equal(4, sz.rows)
            assert.is_true(D.WALL_Y + 4 * sz.h + 3 * D.CARD_GAP <= D.WALL_BOTTOM)
        end
    )
end)

describe("S407 K: the link of the badge row to its icon (owner, 2026-12-29, round 7)", function()
    local function box_of(id)
        local x, y = writes[id .. ".offsetXY"]:match("^(%-?%d+) %-(%d+)$")
        return {
            x = tonumber(x),
            y = tonumber(y),
            w = tonumber(writes[id .. ".width"]),
            h = tonumber(writes[id .. ".height"]),
        }
    end

    it(
        "K1. its parts: no pointer, a barely visible dark fill, a darker stroke; declared before the row's content",
        function()
            local xml = D.get_xml()
            assert.are.same({ "Band", "EdgeTop", "EdgeBottom", "EdgeLeft", "EdgeRight", "Line" }, D.LINK_PARTS)
            assert.is_nil(D.BADGE_LINK)
            for _, cap in ipairs({ "Red", "Blue" }) do
                assert.is_nil(xml:find('id="engineDecksLinkTab_' .. cap, 1, true))
                local half = xml:match('(<Panel id="engineDecksHalf_' .. cap .. '".-)<Panel id="engineDecksHalf_')
                    or xml
                for _, part in ipairs(D.LINK_PARTS) do
                    local tag = tag_of(xml, "Panel", "engineDecksLink" .. part .. "_" .. cap)
                    assert.are.equal("false", attr(tag, "raycastTarget"), part)
                    assert.are.equal((part == "Band") and D.LINK_BAND or D.LINK_STROKE, attr(tag, "color"), part)
                    -- in the same half, before the badge row and the custom link row (they draw over it, unchanged)
                    local at = half:find('id="engineDecksLink' .. part .. "_" .. cap, 1, true)
                    assert.is_truthy(at, part .. " in its half")
                    assert.is_true(at < half:find('id="engineDecksBadges_' .. cap, 1, true), part .. " before the row")
                    assert.is_true(
                        at < half:find('id="engineDecksCustom_' .. cap, 1, true),
                        part .. " before the link row"
                    )
                end
            end
            -- a dark grey: a slightly visible fill (0.4; 0.18 did not show live), a stronger stroke (about 0.63)
            assert.are.equal("#10101266", D.LINK_BAND)
            assert.are.equal("#0A0A0BA0", D.LINK_STROKE)
            assert.is_true(tonumber(D.LINK_STROKE:sub(8, 9), 16) > tonumber(D.LINK_BAND:sub(8, 9), 16))
        end
    )

    it(
        "K2. the frame round the row, the line from under the chosen labels to the frame; none overlaps another",
        function()
            for _, roles in ipairs({
                { bot = {}, remote = {} },
                { bot = { player2 = true }, remote = {} },
                { bot = { player2 = true }, remote = { player2 = true } },
            }) do -- (human, bot, Hard Blue halves)
                State.bot_players = roles.bot
                State.remote_players = roles.remote
                D.reset()
                record()
                D.open({ red = "sigrith", blue = "vorendal" })
                for _, n in ipairs({ 1, 3 }) do
                    assert.is_true(D.click_icon("blue", n, "Red") or n == 1)
                    local count = #D.ROLE_ICONS[D.sides.blue.role]
                    -- AMENDED S419 (owner, 2026-12-30): the Hard half's row of five has its own slot step
                    local step = D.row_of(D.sides.blue.role).step
                    local r = {}
                    for _, part in ipairs(D.LINK_PARTS) do
                        assert.are.equal("true", writes["engineDecksLink" .. part .. "_Blue.active"], part)
                        r[part] = box_of("engineDecksLink" .. part .. "_Blue")
                    end
                    local t = D.LINK_STROKE_W
                    -- the frame spans the half's icon row and wraps the badge row
                    assert.are.same({ D._icon_x(1, count, step), count * step }, { r.EdgeTop.x, r.EdgeTop.w })
                    assert.is_true(r.EdgeTop.y + t <= D.BADGE_Y and r.EdgeBottom.y >= D.BADGE_Y + D.BADGE_SIZE)
                    assert.is_true(r.EdgeBottom.y + t <= D.COUNT_Y)
                    -- the line: centred on the chosen slot, from just under its second label line's text (inside
                    -- the label box, which is taller than its text) to the frame's top
                    assert.are.equal(D._icon_x(n, count, step) + step / 2, r.Line.x + r.Line.w / 2)
                    assert.are.equal(D.LABEL_Y + D.LABEL_H - 9, r.Line.y)
                    assert.are.equal(r.EdgeTop.y, r.Line.y + r.Line.h, "the line meets the frame")
                    assert.is_true(r.Line.h >= 12, "long enough to see")
                    assert.are.equal(t, r.Line.w)
                    -- no two parts overlap (a translucent seam)
                    for i, a in ipairs(D.LINK_PARTS) do
                        for j, b in ipairs(D.LINK_PARTS) do
                            if i < j then
                                local A, B = r[a], r[b]
                                local apart = A.x + A.w <= B.x
                                    or B.x + B.w <= A.x
                                    or A.y + A.h <= B.y
                                    or B.y + B.h <= A.y
                                assert.is_true(apart, a .. " overlaps " .. b)
                            end
                        end
                    end
                end
            end
        end
    )

    it("K3. Custom picked: the frame stays round the link row; nothing chosen in the row: hidden", function()
        D.open({ red = "sigrith", blue = "vorendal" })
        assert.is_true(D.click_icon("red", 4, "Red"))
        assert.are.equal("false", writes["engineDecksBadges_Red.active"])
        assert.are.equal("true", writes["engineDecksLinkBand_Red.active"])
        assert.are.equal(D._icon_x(4) + D.ICON_STEP / 2, box_of("engineDecksLinkLine_Red").x + D.LINK_STROKE_W / 2)
        local link = box_of("engineDecksLinkEdgeTop_Red")
        assert.is_true(link.y + D.LINK_STROKE_W <= D.CUSTOM_Y)
        assert.is_true(D.CUSTOM_Y + D.CUSTOM_H <= box_of("engineDecksLinkEdgeBottom_Red").y)
    end)
end)

describe("S407 P: the link grows thicker and lighter while the pointer is over the badge row", function()
    it("P1. the row declares the hover handlers; enter: 3 px light stroke; exit: back to 2 px dark", function()
        local xml = D.get_xml()
        D.open({ red = "sigrith", blue = "vorendal" })
        for _, side in ipairs({ "red", "blue" }) do
            local cap = D.CAPS[side]
            local row = tag_of(xml, "Panel", "engineDecksBadges_" .. cap)
            assert.are.equal("onDecksLinkHover_" .. cap, attr(row, "onMouseEnter"))
            assert.are.equal("onDecksLinkHoverEnd_" .. cap, attr(row, "onMouseExit"))
            record()
            _G["onDecksLinkHover_" .. cap]()
            assert.are.equal(tostring(D.LINK_STROKE_HOVER_W), writes["engineDecksLinkEdgeTop_" .. cap .. ".height"])
            assert.are.equal(tostring(D.LINK_STROKE_HOVER_W), writes["engineDecksLinkLine_" .. cap .. ".width"])
            for _, part in ipairs(D.LINK_PARTS) do
                local colour = writes["engineDecksLink" .. part .. "_" .. cap .. ".color"]
                if part == "Band" then
                    assert.is_nil(colour, "the band keeps its fill")
                else
                    assert.are.equal(D.LINK_STROKE_HOVER, colour, part)
                end
            end
            -- the other half is untouched
            assert.is_nil(writes["engineDecksLinkEdgeTop_" .. D.CAPS[D.OTHER[side]] .. ".height"])
            record()
            _G["onDecksLinkHoverEnd_" .. cap]()
            assert.are.equal(tostring(D.LINK_STROKE_W), writes["engineDecksLinkEdgeTop_" .. cap .. ".height"])
            assert.are.equal(D.LINK_STROKE, writes["engineDecksLinkLine_" .. cap .. ".color"])
        end
        assert.is_true(D.LINK_STROKE_HOVER_W > D.LINK_STROKE_W)
        assert.are.equal("#B4B4B8D0", D.LINK_STROKE_HOVER)
    end)

    it("P2. a panel opened again starts with no half hovered", function()
        D.open({ red = "sigrith", blue = "vorendal" })
        _G.onDecksLinkHover_Red()
        record()
        D.open({ red = "sigrith", blue = "vorendal" })
        assert.are.equal(tostring(D.LINK_STROKE_W), writes["engineDecksLinkEdgeTop_Red.height"])
    end)
end)

describe("S407 O: every half opens on the recommended option (owner, 2026-12-29)", function()
    it("O1. the order: Male Lab pick, then Malediction Stats, then the box deck / Base", function()
        assert.are.same({
            human = { "malelab", "mstats", "official" },
            bot = { "malelab", "mstats", "official" },
            -- AMENDED S419 (owner, 2026-12-30): the Hard half's deck opens as a deck half's does (its style on the
            -- Strategist where the deck has notes: spec/s419_deck_style_split_spec.lua)
            agent = { "malelab", "mstats", "official" },
        }, D.DEFAULT_ORDER)
    end)

    it("O2. a player's and a scripted bot's half: the first available icon of the order, per Seeker", function()
        for _, bot in ipairs({ false, true }) do
            State.bot_players = bot and { player2 = true } or {}
            State.remote_players = {}
            for _, key in ipairs(KEYS) do
                D.reset()
                D.open({ red = "sigrith", blue = key })
                local s = D.sides.blue
                assert.are.equal(bot and "bot" or "human", s.role)
                local want = "official"
                for _, k in ipairs({ "malelab", "mstats" }) do
                    if D.icon_available(s, k) then
                        want = (k == "mstats") and "community" or k
                        break
                    end
                end
                assert.are.equal(want, s.choice, key)
                -- never the box deck while the Seeker has a community list
                if #(DECK_LISTS[key].community or {}) > 0 then
                    assert.are_not.equal("official", s.choice, key)
                end
                -- a Male Lab pick whose cards are the Malediction Stats list is greyed: the half opens on that list
                if FROM_MSTATS[key] and not D.icon_available(s, "malelab") then
                    assert.are.equal("community", s.choice, key)
                end
                assert.is_false(s.ready)
            end
        end
    end)

    -- AMENDED S419 (owner, 2026-12-30): the deck as a deck half opens on (the Male Lab pick, or the Malediction Stats
    -- list where the pick is that very list), played as the Strategist: "malelab" or "mstats" (was "malelab" for all)
    it("O3. the Hard half opens on the recommended deck with the Strategist; the player can still switch", function()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        for _, key in ipairs(KEYS) do
            D.reset()
            D.open({ red = "sigrith", blue = key })
            assert.are.equal("agent", D.sides.blue.role)
            -- AMENDED S420 (owner, 2026-12-30): a Stats list that is the Male Lab pick plays "malelab" too
            local want = (D.icon_available(D.sides.blue, "malelab") or D.stats_is_pick(D.sides.blue)) and "malelab"
                or "mstats"
            assert.are.equal(want, D.sides.blue.style, key)
            assert.are.equal("strategist", D.sides.blue.play, key)
        end
        assert.is_true(D.click_style("blue", 1, "Red"))
        assert.are.equal("official", D.sides.blue.style)
        assert.is_true(D.choose("red", "official"))
        assert.are.equal("official", D.sides.red.choice)
    end)
end)

describe("S407 B: the badge pictures", function()
    it("B1. every badge is a registered Steam Cloud asset", function()
        local found = {}
        for _, a in ipairs(Setup.faction_assets()) do
            found[a.name] = a.url
        end
        for _, g in ipairs(D.BADGE_GROUPS) do
            for _, k in ipairs(D.BADGES[g]) do
                assert.is_truthy(
                    (found["engineMenu_badge_" .. k] or ""):find(
                        "^https://steamusercontent%-a%.akamaihd%.net/ugc/%d+/%x+/$"
                    ),
                    k
                )
            end
        end
    end)
end)

-- AMENDED S419 (owner, 2026-12-30): the Hard half's three styles (each a deck with its style) became three deck icons
-- and two style icons, chosen apart (spec/s419_deck_style_split_spec.lua). The old style ICONS stay for the chat's
-- style names (AgentLink.style_label); these tests keep what still holds of them.
describe("S407 H: the Hard opponent's styles", function()
    before_each(function()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
    end)

    it("H1. the old style icons' labels stay for the chat; the row is the decks then Base and Strategist", function()
        assert.are.same({ "official", "mstats", "malelab", "play_base", "play_strategist" }, D.ROLE_ICONS.agent)
        assert.are.same({ "play_base", "play_strategist" }, D.STYLES)
        assert.are.equal("Base", D.ICONS.style_official.label)
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Strategist (recommended list)", D.ICONS.style_malelab.label)
        assert.are.equal("Strategist (Malediction Stats)", D.ICONS.style_mstats.label)
        assert.is_nil(D.ICONS.style_strategist)
        assert.is_nil(D.ICONS.style_ranked)
    end)

    it(
        "H4. the Male Lab pick with the Strategist, ranked-based (Vorendal): its deck, its badges, malelab sent",
        function()
            D.open({ red = "sigrith", blue = "vorendal" })
            assert.is_true(D.click_icon("blue", 3, "Red"))
            assert.are.equal("malelab", D.picked_icon(D.sides.blue))
            assert.are.same({ "deck_mgg", "advice_mstats", "advice_sotm", "tuned_malelab" }, shown("Blue"))
            local ml = DECK_LISTS.vorendal.malelab[1]
            local c = D.choice_of("blue")
            assert.are.same({ "malelab", "malelab", ml.name }, { c.kind, c.style, c.name })
            assert.is_true(same(ml.cards, c.cards))
            onConfirmDecks()
            assert.are.equal(1, #sent)
            assert.are.equal("malelab", sent[1].style)
            assert.are.same({ kind = "malelab", name = ml.name }, sent[1].deck)
        end
    )

    -- (S419: the Male Lab pick that is the Malediction Stats list is greyed on the Hard half too, as on a deck half;
    -- that list with the Strategist plays "mstats")
    it("H4b. its pick the Malediction Stats list (Griza): the pick greyed, the list with the Strategist", function()
        D.open({ red = "sigrith", blue = "griza" })
        assert.is_false(D.icon_available(D.sides.blue, "malelab"))
        assert.is_false(D.click_icon("blue", 3, "Red"))
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended\nsame as Stats list", writes["engineDecksIconLabel_Blue_3.text"])
        -- AMENDED S420 (owner, 2026-12-30): that list is the pick: our notes on it, "malelab", with its advice and
        -- the pick's badge
        assert.are.equal("malelab", D.sides.blue.style)
        local want = { "deck_mstats" }
        for _, c in ipairs(DECK_LISTS.griza.malelab_advice_keys) do
            want[#want + 1] = "advice_" .. c
        end
        want[#want + 1] = "tuned_malelab"
        assert.are.same(want, shown("Blue"))
    end)

    -- AMENDED S420 (owner, 2026-12-30): Thundersteps' Stats list is its Male Lab pick, so it plays "malelab"
    it("H5. the Malediction Stats list (the pick) with the Strategist: the connector gets malelab", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_true(D.click_icon("blue", 2, "Red"))
        assert.is_true(D.click_style("blue", 2, "Red"))
        local cl = DECK_LISTS.thundersteps.community[1]
        local c = D.choice_of("blue")
        assert.are.same({ "community", "malelab", cl.name }, { c.kind, c.style, c.name })
        onConfirmDecks()
        assert.are.equal("malelab", sent[1].style)
        assert.are.same({ kind = "community", name = cl.name }, sent[1].deck)
    end)

    it("H6. a Seeker with no Malediction Stats list: that deck greyed and inert", function()
        D.open({ red = "thundersteps", blue = "sigrith" })
        assert.is_false(D.click_icon("blue", 2, "Red"))
        assert.are.equal("malelab", D.sides.blue.style)
        assert.are.equal("Malediction Stats\nno list yet", writes["engineDecksIconLabel_Blue_2.text"])
        assert.are.equal(D.COLOR.dim, writes["engineDecksIconLabel_Blue_2.color"])
    end)

    it("H7. the old style keys cannot be picked any more", function()
        D.open({ red = "sigrith", blue = "vorendal" })
        for _, k in ipairs({ "style_strategist", "style_ranked", "style_official", "style_malelab", "style_mstats" }) do
            assert.is_false(D.choose("blue", k), k)
        end
        assert.are.equal("malelab", D.sides.blue.style)
    end)
end)

describe("S407 S: Setup and the Workshop's presets", function()
    it("S1. the confirm records kind malelab and builds the list in place of the box deck", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        assert.is_true(D.choose("red", "malelab"))
        onConfirmDecks()
        local ml = DeckBuild.lists_for("sigrith").malelab[1]
        assert.are.same(
            { kind = "malelab", name = ml.name, seeker = "sigrith", cards = ml.cards },
            State.players.player1.deck_source
        )
        assert.are.same(ml.cards, unpacked[1].opts.cards)
    end)

    it("S2. a Workshop preset of kind ranked still plays its list; an agent half plays it with Base", function()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        D.open({ red = "sigrith", blue = "thundersteps" })
        local rl = DECK_LISTS.thundersteps.ranked[1]
        local mine = DECK_LISTS.sigrith.official.cards
        assert.is_true(D.preset({
            red = { seeker = "sigrith", kind = "custom", name = "Mine", cards = mine },
            blue = { seeker = "thundersteps", kind = "ranked", name = rl.name, cards = rl.cards },
        }))
        local c = D.choice_of("blue")
        assert.are.same({ "ranked", "official" }, { c.kind, c.style })
        -- AMENDED S419 (owner, 2026-12-30): the Hard half's style is its own icon: Base lit (the deck's kind, a
        -- top-ranked list, has no Decks-screen icon)
        assert.is_true(D.play_picked(D.sides.blue, "play_base"))
        assert.is_false(D.play_picked(D.sides.blue, "play_strategist"))
    end)
end)
