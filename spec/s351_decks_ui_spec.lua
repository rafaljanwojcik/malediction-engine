-- S351 (Decks screen, stage S2): the Decks panel itself (lua/decks_ui.lua): its XML, the painting of a half from
-- the real deck lists, who may click where, Ready and the confirm, the Hard opponent's style icons, the custom
-- import inside a half, the hidden custom wall, the enlarged card per viewer, and Start.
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

local writes

---Record UI.setAttribute as writes["id.attr"] = value (the last write wins).
local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

local confirmed

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    record()
    confirmed = nil
    -- the confirm's other end is Setup's (s352); here it only records what it was handed
    Setup.confirm_decks = function(choices)
        confirmed = choices
        return true
    end
    DecksUI.reset()
end)

after_each(function()
    DecksUI.reset()
    _tts_mock.restore()
end)

local function read_src(path)
    local f = assert(io.open(path, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

---A minimal XML well-formedness walk: every open tag closed in order, self-closing tags skipped.
local function check_balanced(xml)
    local stack = {}
    for slash, name, rest in xml:gmatch("<(/?)([%w]+)([^>]*)>") do
        if slash == "/" then
            local top = table.remove(stack)
            assert.are.equal(top, name, "closing " .. name .. " but " .. tostring(top) .. " is open")
        elseif rest:sub(-1) ~= "/" then
            stack[#stack + 1] = name
        end
    end
    assert.are.equal(0, #stack, "unclosed: " .. table.concat(stack, ","))
end

describe("S351 A: the panel's XML", function()
    it("A1. is ASCII, has no double hyphen, is balanced, and every id is unique and starts with engine", function()
        local xml = DecksUI.get_xml()
        assert.is_nil(xml:find("[\128-\255]"), "non-ASCII byte in the Decks XML")
        assert.is_nil(xml:find("--", 1, true))
        check_balanced(xml)
        local seen = {}
        for id in xml:gmatch('id="([^"]+)"') do
            assert.is_truthy(id:find("^engine"), id)
            assert.is_nil(seen[id], id .. " declared twice")
            seen[id] = true
        end
        assert.is_true(seen["engineDecksPanel"])
    end)

    it("A2. the panel, the loading state, Start and every wall slot are declared hidden", function()
        local xml = DecksUI.get_xml()
        assert.is_truthy(xml:find('<Panel id="engineDecksPanel" active="false"', 1, true))
        assert.is_truthy(xml:find('<Panel id="engineDecksLoad" active="false"', 1, true))
        assert.is_truthy(xml:find('<Button id="engineDecksStartBtn" active="false"', 1, true))
        for _, cap in ipairs({ "Red", "Blue" }) do
            local n = 0
            for _ in xml:gmatch('<Panel id="engineDecksCard_' .. cap .. '_%d+" active="false"') do
                n = n + 1
            end
            assert.are.equal(DecksUI.SLOTS, n, cap)
        end
    end)

    it("A3. every handler the XML names is a global function", function()
        local xml = DecksUI.get_xml()
        local n = 0
        for attr, fn in xml:gmatch('%s(on%u%a*)="([%w_]+)"') do
            assert.are.equal("function", type(_G[fn]), attr .. "=" .. fn)
            n = n + 1
        end
        assert.is_true(n > 70)
        for _, fn in ipairs({ "onDecksReadyRed", "onDecksReadyBlue", "onDecksStart", "onConfirmDecks" }) do
            assert.are.equal("function", type(_G[fn]), fn)
        end
    end)

    it("A4. the enlarged card: one panel per viewer; Red's only Red sees, Blue's only Blue, All everyone", function()
        local xml = DecksUI.get_xml()
        assert.is_truthy(
            xml:find('<Panel id="engineDecksBig_Red" active="false" raycastTarget="false" visibility="Red"', 1, true)
        )
        assert.is_truthy(
            xml:find('<Panel id="engineDecksBig_Blue" active="false" raycastTarget="false" visibility="Blue"', 1, true)
        )
        local all = xml:match('<Panel id="engineDecksBig_All"[^>]*>')
        assert.is_truthy(all)
        assert.is_nil(all:find("visibility", 1, true))
    end)

    it("A5. every literal id decks_ui.lua writes is declared literally (the s37 fence, for its own helper)", function()
        local src = read_src("lua/decks_ui.lua")
        local declared = {}
        for id in src:gmatch('id="([%w_]+)"') do
            declared[id] = true
        end
        -- AMENDED S383: the wait card is built by DecksUI.wait_card_xml from its id (one builder for three cards), so
        -- its ids are read out of the XML the panel installs rather than out of the source text
        for id in DecksUI.get_xml():gmatch('id="([%w_]+)"') do
            declared[id] = true
        end
        local n = 0
        for _, writer in ipairs({ "_set", "_paint" }) do
            for id in src:gmatch("D%." .. writer .. '%(%s*"([%w_]+)"%s*,') do
                n = n + 1
                assert.is_true(declared[id] == true, id .. " is written but not declared literally")
            end
        end
        assert.is_true(n >= 8)
    end)

    it("A6. every image the XML or the icon table names is a registered asset", function()
        local known = {}
        for _, a in ipairs(Setup.faction_assets()) do
            known[a.name] = true
        end
        for name in DecksUI.get_xml():gmatch('image="([%w_]+)"') do
            assert.is_true(known[name] == true, name)
        end
        for key, icon in pairs(DecksUI.ICONS) do
            -- AMENDED S394: the Top ranked picture is named before the owner registers it; until then the icon
            -- draws its glyph (DecksUI.image_known; s394 I9). Every other icon's picture is registered.
            if icon.image ~= nil and not known[icon.image] then
                assert.are.equal("ranked", key)
                assert.is_nil(DecksUI.icon_picture(icon, "red", 46), key)
            end
            assert.is_truthy(icon.glyph and icon.line1 and icon.line2, key)
        end
    end)
end)

-- AMENDED S407 (owner, 2026-12-29, final order): Malediction Stats before Male Lab: a human or bot half's Malediction
-- Stats is its second icon (as before S407); the Hard half's Strategist (Malediction Stats) is its second style and
-- the Strategist (Male Lab pick) its third
describe("S351 B: a half painted from the real lists", function()
    it("B1. friend game: names, portrait, icons, the wall and the count line", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("true", writes["engineDecksPanel.active"])
        assert.are.equal("RED - SIGRITH ANDRAVOS", writes["engineDecksName_Red.text"])
        assert.are.equal("BLUE - THUNDERSTEPS", writes["engineDecksName_Blue.text"])
        assert.are.equal("engineSeekerPortrait_sigrith", writes["engineDecksPortrait_Red.image"])
        -- Sigrith has no community list: greyed, "no list yet"; Thundersteps has
        assert.are.equal("Malediction Stats\nno list yet", writes["engineDecksIconLabel_Red_2.text"])
        -- AMENDED 2026-12-28: Malediction Stats shows its logo, faded when there is no list
        assert.are.equal("#FFFFFF55", writes["engineDecksIconImg_Red_2.color"])
        assert.are.equal("Malediction Stats\ncommunity list", writes["engineDecksIconLabel_Blue_2.text"])
        -- AMENDED S407: a half opens on the recommended option (Sigrith: the Male Lab pick, the third icon); the
        -- wall below is the box deck's, so pick it
        assert.are.equal(DecksUI.COLOR.gold, writes["engineDecksIconRing_Red_3.color"])
        assert.is_true(DecksUI.click_icon("red", 1, "Red"))
        assert.are.equal(DecksUI.COLOR.gold, writes["engineDecksIconRing_Red_1.color"])
        local lists = DeckBuild.lists_for("sigrith")
        local entries = lists.official.entries
        for i = 1, DecksUI.SLOTS do
            assert.are.equal(entries[i] and "true" or "false", writes["engineDecksCard_Red_" .. i .. ".active"], i)
        end
        local e = entries[1]
        local col = e.face.cell % e.face.cols
        local row = math.floor(e.face.cell / e.face.cols)
        assert.are.equal(e.face.url, writes["engineDecksCardImg_Red_1.image"])
        -- AMENDED S389: the card size in use follows the rows the deck needs (DecksUI.card_size)
        local sz = DecksUI.card_size("red")
        assert.are.same(DecksUI.card_size_for(#entries), sz)
        assert.are.equal(tostring(e.face.cols * sz.w), writes["engineDecksCardImg_Red_1.width"])
        assert.are.equal(tostring(e.face.rows * sz.h), writes["engineDecksCardImg_Red_1.height"])
        assert.are.equal(string.format("%d %d", -col * sz.w, row * sz.h), writes["engineDecksCardImg_Red_1.offsetXY"])
        assert.are.equal(tostring(e.count), writes["engineDecksCardN_Red_1.text"])
        assert.are.equal(DecksUI.EDGE[e.card_type], writes["engineDecksCardEdge_Red_1.color"])
        local units, channel, swift, items = 0, 0, 0, 0
        for _, x in ipairs(entries) do
            if x.card_type == "unit" then
                units = units + x.count
            elseif x.card_type == "channel" then
                channel = channel + x.count
            elseif x.card_type == "swift" then
                swift = swift + x.count
            elseif x.card_type == "attachment" then
                items = items + x.count
            end
        end
        local want = "30 cards | Units " .. units
        if items > 0 then
            want = want .. " | Items " .. items
        end
        want = want .. " | Channel " .. channel .. " | Swift " .. swift
        assert.are.equal(want, writes["engineDecksCount_Red.text"])
        assert.are.equal("Red is choosing", writes["engineDecksStatus_Red.text"])
        assert.are.equal("true", writes["engineDecksReady_Red.active"])
    end)

    it("B2. Malediction Stats: inert without a list; with one the wall and hint follow the first list", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_false(DecksUI.click_icon("red", 2, "Red"))
        -- AMENDED S407: a half opens on the recommended option (Sigrith: the Male Lab pick); the inert click keeps it
        assert.are.equal("malelab", DecksUI.choice_of("red").kind)
        assert.is_true(DecksUI.click_icon("blue", 2, "Blue"))
        local cv = DeckBuild.lists_for("thundersteps").community[1]
        local c = DecksUI.choice_of("blue")
        assert.are.equal("community", c.kind)
        assert.are.equal(cv.name, c.name)
        assert.are.same(cv.cards, c.cards)
        assert.are.equal(cv.entries[1].face.url, writes["engineDecksCardImg_Blue_1.image"])
        assert.are.equal(DecksUI.COLOR.gold, writes["engineDecksIconRing_Blue_2.color"])
        assert.are.equal(DecksUI.COLOR.frame, writes["engineDecksIconRing_Blue_1.color"])
        assert.is_truthy(writes["engineDecksHint_Blue.text"]:find("Malediction Stats", 1, true))
    end)
end)

describe("S351 C: who may click a half", function()
    it("C1. hot seat: anyone, either half", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_true(DecksUI.click_icon("blue", 2, "Red"))
        assert.is_true(DecksUI.click_ready("red", "Blue"))
    end)

    it("C2. two seated humans: a half answers only its own colour (icons, Ready, link, load)", function()
        State.hot_seat = false
        DecksUI.open({ red = "griza", blue = "thundersteps" })
        assert.is_false(DecksUI.click_icon("red", 2, "Blue"))
        assert.is_false(DecksUI.click_ready("red", "Blue"))
        assert.is_false(DecksUI.click_ready("red", "White"))
        DecksUI.set_url("red", "https://x/y", "Blue")
        assert.are.equal("", DecksUI.sides.red.url)
        assert.is_true(DecksUI.click_icon("red", 2, "Red"))
        assert.is_true(DecksUI.click_ready("red", "Red"))
        assert.is_nil(confirmed)
    end)

    it("C3. a bot's half answers the human's colour; the bot half has no Ready and no Custom", function()
        State.hot_seat = false
        State.bot_players = { player2 = true }
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("bot", DecksUI.sides.blue.role)
        assert.are.equal("YOU - SIGRITH ANDRAVOS", writes["engineDecksName_Red.text"])
        assert.is_truthy(writes["engineDecksName_Blue.text"]:find(" BOT - THUNDERSTEPS", 1, true))
        assert.are.equal("false", writes["engineDecksReady_Blue.active"])
        -- AMENDED S394: a bot half has three icons (Top ranked third): the fourth slot, Custom's, is hidden
        assert.are.equal("false", writes["engineDecksIconRing_Blue_4.active"])
        assert.is_false(DecksUI.click_icon("blue", 2, "Blue"))
        assert.is_true(DecksUI.click_icon("blue", 2, "Red"))
        assert.is_false(DecksUI.choose("blue", "custom"))
    end)
end)

describe("S351 D: Ready and the confirm", function()
    it("D1. both halves Ready: Setup.confirm_decks gets each half's choice; the panel goes to loading", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        -- AMENDED S407: a half opens on the recommended option; Red picks the box deck
        DecksUI.click_icon("red", 1, "Red")
        DecksUI.click_icon("blue", 2, "Blue")
        DecksUI.click_ready("red", "Red")
        assert.is_nil(confirmed)
        assert.are.equal("Red is ready", writes["engineDecksStatus_Red.text"])
        assert.are.equal("UNDO READY", writes["engineDecksReady_Red.text"])
        DecksUI.click_ready("blue", "Blue")
        assert.is_truthy(confirmed)
        assert.are.equal("sigrith", confirmed.red.seeker)
        assert.are.equal("official", confirmed.red.kind)
        assert.are.same(DeckBuild.lists_for("sigrith").official.cards, confirmed.red.cards)
        assert.are.equal("community", confirmed.blue.kind)
        assert.are.equal("loading", DecksUI.stage)
        assert.are.equal("false", writes["engineDecksHalves.active"])
        assert.are.equal("true", writes["engineDecksLoad.active"])
        assert.are.equal("SIGRITH ANDRAVOS  vs  THUNDERSTEPS", writes["engineDecksTitle.text"])
    end)

    it("D2. a change after Ready un-readies the half", function()
        DecksUI.open({ red = "thundersteps", blue = "sigrith" })
        DecksUI.click_ready("red", "Red")
        assert.is_true(DecksUI.sides.red.ready)
        DecksUI.click_icon("red", 2, "Red")
        assert.is_false(DecksUI.sides.red.ready)
        assert.are.equal("READY", writes["engineDecksReady_Red.text"])
    end)

    it("D3. against a bot one Ready (the human's) confirms, with the bot's community pick", function()
        State.bot_players = { player2 = true }
        DecksUI.open({ red = "sigrith", blue = "polinore" })
        DecksUI.click_icon("blue", 2, "Red")
        DecksUI.click_ready("red", "Red")
        assert.are.equal("community", confirmed.blue.kind)
        assert.are.equal(DeckBuild.lists_for("polinore").community[1].name, confirmed.blue.name)
    end)

    it(
        "D4. onConfirmDecks: every human half Ready with its choice; a custom pick with no deck plays Official",
        function()
            DecksUI.open({ red = "sigrith", blue = "thundersteps" })
            DecksUI.choose("red", "custom")
            DecksUI.choose("blue", "mstats")
            assert.is_true(onConfirmDecks())
            assert.are.equal("official", confirmed.red.kind)
            assert.are.equal("community", confirmed.blue.kind)
            assert.is_false(onConfirmDecks())
        end
    )

    it("D5. bot against bot: the decks are confirmed as the screen opens", function()
        State.bot_players = { player1 = true, player2 = true }
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_truthy(confirmed)
        assert.are.equal("loading", DecksUI.stage)
    end)

    it("D6. a refused confirm puts the halves back, nobody ready, the reason on the status lines", function()
        Setup.confirm_decks = function()
            return false, "no Seeker for Red"
        end
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        onConfirmDecks()
        assert.are.equal("choose", DecksUI.stage)
        assert.is_false(DecksUI.sides.red.ready)
        assert.are.equal("true", writes["engineDecksHalves.active"])
        assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("no Seeker for Red", 1, true))
    end)
end)

describe("S351 E: the Hard opponent's half", function()
    local sent

    before_each(function()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        sent = {}
        rawset(_G, "AgentLink", rawget(_G, "AgentLink") or {})
        _G.AgentLink.on_hard_style_ready = function(style, seeker, deck)
            sent[#sent + 1] = { style = style, seeker = seeker, deck = deck }
            return true
        end
    end)

    -- AMENDED S384 (owner, 2026-12-28): the styles are text pills now (spec/s384_hard_style_pills_spec.lua), and
    -- the style called "Official" is labelled "Base"; the key sent stays "official" (E2..E4)
    -- AMENDED S407 (owner, 2026-12-29): the styles are icons again (Base, Strategist (Male Lab), Strategist
    -- (Malediction Stats); spec/s407_male_lab_spec.lua); the box-deck Strategist left the menu
    -- AMENDED S419 (owner, 2026-12-30): the Hard half chooses its deck (the three deck icons) and its play style
    -- (Base, Strategist) apart (spec/s419_deck_style_split_spec.lua); the hint says both
    it("E1. three deck icons and two style icons with their labels; the hint; no Ready, no Custom", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("agent", DecksUI.sides.blue.role)
        assert.are.equal("HARD OPPONENT - THUNDERSTEPS", writes["engineDecksName_Blue.text"])
        assert.are.equal(
            "choose its deck and play style - styles are not harder levels",
            writes["engineDecksHint_Blue.text"]
        )
        assert.are.equal("Official Box Deck\n", writes["engineDecksIconLabel_Blue_1.text"])
        assert.are.equal("Malediction Stats\ncommunity list", writes["engineDecksIconLabel_Blue_2.text"])
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended\nsame as Stats list", writes["engineDecksIconLabel_Blue_3.text"])
        assert.are.equal("Base\nplays from the board", writes["engineDecksIconLabel_Blue_4.text"])
        assert.are.equal("Strategist\nplans, keeps notes", writes["engineDecksIconLabel_Blue_5.text"])
        assert.are.equal("true", writes["engineDecksIconRing_Blue_5.active"])
        assert.are.equal("false", writes["engineDecksReady_Blue.active"])
        assert.is_false(DecksUI.choose("blue", "custom"))
    end)

    -- AMENDED S419: the Male Lab pick with the Strategist (Thundersteps' pick is its Stats list, so greyed: Vorendal)
    it("E2. Strategist (Male Lab) plays the Male Lab pick; Ready sends the style before the confirm", function()
        DecksUI.open({ red = "sigrith", blue = "vorendal" })
        DecksUI.click_icon("blue", 3, "Red")
        DecksUI.click_icon("blue", 5, "Red")
        DecksUI.click_ready("red", "Red")
        assert.are.equal(1, #sent)
        local ml = DeckBuild.lists_for("vorendal").malelab[1]
        assert.are.same(
            { style = "malelab", seeker = "vorendal", deck = { kind = "malelab", name = ml.name } },
            sent[1]
        )
        assert.are.equal("malelab", confirmed.blue.kind)
    end)

    it("E3. Malediction Stats style implies its community deck, named by its community_decks key", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.click_icon("blue", 2, "Red")
        onConfirmDecks()
        local cv = DeckBuild.lists_for("thundersteps").community[1]
        -- AMENDED S420 (owner, 2026-12-30): Thundersteps' Stats list is its Male Lab pick: our notes on those cards
        -- ("malelab"); a Stats list that is not the pick keeps "mstats" (spec/s420_workshop_unpaired_spec.lua C3)
        assert.are.same(
            { style = "malelab", seeker = "thundersteps", deck = { kind = "community", name = cv.name } },
            sent[1]
        )
        assert.are.equal("community", confirmed.blue.kind)
        assert.are.same(cv.cards, confirmed.blue.cards)
    end)

    -- (S419: slot 2 is now the Malediction Stats DECK icon, greyed the same way; the assertions stand as they were)
    it("E4. a Seeker with no community list: the style icon is greyed and inert", function()
        DecksUI.open({ red = "thundersteps", blue = "sigrith" })
        -- AMENDED S384: the greyed pill (was the greyed icon's "no list yet" label). AMENDED S407: the greyed icon
        -- again
        assert.are.equal(DecksUI.COLOR.dim, writes["engineDecksIconLabel_Blue_2.color"])
        assert.is_false(DecksUI.click_icon("blue", 2, "Red"))
        onConfirmDecks()
        -- AMENDED S407: a half opens on the recommended option (Sigrith: Strategist (Male Lab)); the inert click
        -- keeps it
        assert.are.equal("malelab", sent[1].style)
    end)
end)

describe("S351 F: a custom deck inside the half", function()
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

    it("F1. a deck of another Seeker switches the half's Seeker (name, portrait, lists)", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        assert.are.equal("true", writes["engineDecksCustom_Red.active"])
        assert.is_true(DecksUI.apply_import("red", import_of("griza")))
        assert.are.equal("griza", DecksUI.sides.red.seeker)
        assert.are.equal("engineSeekerPortrait_griza", writes["engineDecksPortrait_Red.image"])
        assert.are.equal("RED - GRIZA", writes["engineDecksName_Red.text"])
        local c = DecksUI.choice_of("red")
        assert.are.equal("custom", c.kind)
        assert.are.equal("griza", c.seeker)
        assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("Seeker switched to Griza", 1, true))
        onConfirmDecks()
        assert.are.equal("custom", confirmed.red.kind)
        assert.are.equal("griza", confirmed.red.seeker)
    end)

    it("F2. refused: unknown cards, a bad list, no box for its Seeker; the choice stays", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        local bad = import_of("griza")
        bad.unknown = { "Nope" }
        assert.is_false(DecksUI.apply_import("red", bad))
        assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("Nope", 1, true))
        bad = import_of("griza")
        local name = next(bad.cards)
        bad.cards[name] = nil
        assert.is_false(DecksUI.apply_import("red", bad))
        assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("refused", 1, true))
        bad = import_of("griza")
        bad.seeker_key = nil
        assert.is_false(DecksUI.apply_import("red", bad))
        assert.is_false(DecksUI.apply_import("red", nil, "the deck builder did not answer (404)"))
        assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("404", 1, true))
        assert.are.equal("sigrith", DecksUI.sides.red.seeker)
        assert.is_nil(DecksUI.sides.red.custom)
        assert.is_false(DecksUI.click_ready("red", "Red"))
    end)

    it("F3. online the wall, the link row and the cards are its owner's only; the count line stays", function()
        State.hot_seat = false
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        assert.are.equal("Red", writes["engineDecksCustom_Red.visibility"])
        DecksUI.apply_import("red", import_of("griza"))
        assert.are.equal("Red", writes["engineDecksWall_Red.visibility"])
        assert.are.equal("true", writes["engineDecksHidden_Red.active"])
        local cover = writes["engineDecksHidden_Red.visibility"]
        assert.is_truthy(cover:find("Blue", 1, true))
        assert.is_falsy(("|" .. cover .. "|"):find("|Red|", 1, true))
        assert.are.equal("30 cards | custom deck", writes["engineDecksCount_Red.text"])
        -- a community list is public
        DecksUI.choose("red", "official")
        assert.are.equal("", writes["engineDecksWall_Red.visibility"])
        assert.are.equal("false", writes["engineDecksHidden_Red.active"])
    end)

    it("F3b. a second player sitting down mid-choice hides the custom wall at once", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        DecksUI.apply_import("red", import_of("griza"))
        assert.are.equal("", writes["engineDecksWall_Red.visibility"])
        Bridge.refresh_hot_seat = function()
            State.hot_seat = false
        end
        onPlayerChangeColor("Blue")
        assert.are.equal("Red", writes["engineDecksWall_Red.visibility"])
        assert.are.equal("true", writes["engineDecksHidden_Red.active"])
    end)

    it("F4. hot seat: a custom wall is shown to all", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        DecksUI.apply_import("red", import_of("griza"))
        assert.are.equal("", writes["engineDecksWall_Red.visibility"])
        assert.are.equal("false", writes["engineDecksHidden_Red.active"])
    end)

    it("F5. LOAD fetches the typed link; a reply after the screen reopened changes nothing", function()
        local asked, cb = nil, nil
        DeckBuild.fetch_import = function(url, f)
            asked, cb = url, f
            return true
        end
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        _G.onDecksUrl_Red({ color = "Red" }, "https://malediction.gg/deck/1/tts")
        _G.onDecksLoadUrl_Red({ color = "Red" })
        assert.are.equal("https://malediction.gg/deck/1/tts", asked)
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        cb(import_of("griza"))
        assert.are.equal("sigrith", DecksUI.sides.red.seeker)
        -- and the live one is used
        DecksUI.choose("red", "custom")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/2/tts")
        cb(import_of("griza"))
        assert.are.equal("griza", DecksUI.sides.red.seeker)
    end)
end)

describe("S351 G: the enlarged card", function()
    -- AMENDED S381 (owner, 2026-12-28): on the hovered card's OWN half, beside it (was: over the other half)
    it("G1. hot seat: the shared panel, on the card's own half; leaving hides it", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        -- AMENDED S407: a half opens on the recommended option; the card below is the box deck's
        DecksUI.choose("red", "official")
        _G.onDecksCardHover_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
        -- AMENDED S386 (owner, second review): a hover only lifts the card; the full-size card comes on a click
        _G.onDecksCardClick_Red({ color = "Red" }, "-1", "engineDecksCard_Red_3")
        local e = DeckBuild.lists_for("sigrith").official.entries[3]
        assert.are.equal("true", writes["engineDecksBig_All.active"])
        assert.are.equal(e.face.url, writes["engineDecksBigImg_All.image"])
        assert.are.equal(tostring(e.face.cols * DecksUI.BIG_W), writes["engineDecksBigImg_All.width"])
        local x = tonumber(writes["engineDecksBig_All.offsetXY"]:match("^(%-?%d+)"))
        assert.is_true(x >= DecksUI.HALF_X.red and x + DecksUI.BIG_W + 6 <= DecksUI.HALF_X.red + DecksUI.HALF_W)
        _G.onDecksCardHoverEnd_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
        -- AMENDED 2026-12-28 (owner): the full-size card stays when the pointer leaves (S390: its arrows step
        -- through the wall); a click on it closes it
        assert.are.equal("true", writes["engineDecksBig_All.active"])
        _G.onDecksBigClose({ color = "Red" })
        assert.are.equal("false", writes["engineDecksBig_All.active"])
        assert.is_nil(writes["engineDecksBig_Red.active"])
    end)

    it("G2. online: the hovering colour's own panel only; a spectator's hover shows nothing", function()
        State.hot_seat = false
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        _G.onDecksCardHover_Blue({ color = "Blue" }, nil, "engineDecksCard_Blue_1")
        -- AMENDED S386 (owner, second review): a hover only lifts the card; the full-size card comes on a click
        _G.onDecksCardClick_Blue({ color = "Blue" }, "-1", "engineDecksCard_Blue_1")
        assert.are.equal("true", writes["engineDecksBig_Blue.active"])
        assert.is_nil(writes["engineDecksBig_Red.active"])
        assert.is_nil(writes["engineDecksBig_All.active"])
        _G.onDecksCardHover_Red({ color = "White" }, nil, "engineDecksCard_Red_1")
        _G.onDecksCardClick_Red({ color = "White" }, "-1", "engineDecksCard_Red_1")
        assert.is_nil(writes["engineDecksBig_Red.active"])
        assert.is_nil(writes["engineDecksBig_All.active"])
        -- a hover on an empty slot or a foreign id shows nothing
        assert.is_false(DecksUI.hover("red", "engineDecksCard_Red_32", true, "Red"))
        assert.is_false(DecksUI.hover("red", "seekerRedCard", true, "Red"))
    end)
end)

describe("S351 H: loading and Start", function()
    it("H1. Start shows only once loading is done; it answers a pending setup_ready, else nothing", function()
        assert.is_false(DecksUI.show_start())
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_false(DecksUI.show_start())
        onConfirmDecks()
        assert.is_true(DecksUI.show_start())
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.are.equal("100", writes["engineDecksLoadBar.percentage"])
        assert.is_false(DecksUI.click_start("Blue"))
        -- another decision up (not the start's): Start leaves it alone
        State.set_pending_decision({
            type = "mulligan",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
        assert.is_false(DecksUI.click_start("Blue"))
        assert.are.equal("mulligan", State.pending_decision.type)
        State.pending_decision = nil
        local ran = 0
        State.set_pending_decision({
            type = "setup_ready",
            player_key = "player1",
            context = {},
            callback = function()
                ran = ran + 1
            end,
        })
        onDecksStart({ color = "Blue" })
        assert.are.equal(1, ran)
        assert.is_nil(State.pending_decision)
    end)

    it(
        "H3. a Decks-panel loading session draws in the panel and leaves its bar full; the overlay is untouched",
        function()
            local id = Loading.begin("decks", { "Red", "Blue" }, "decks")
            assert.are.equal("0", writes["engineDecksLoadBar.percentage"])
            assert.are.equal("Unpacking the decks...", writes["engineDecksLoadHint.text"])
            Loading.set_part(id, "Red", 1)
            assert.are.equal("50", writes["engineDecksLoadBar.percentage"])
            assert.is_true(Loading.finish(id))
            assert.are.equal("100", writes["engineDecksLoadBar.percentage"])
            assert.is_nil(writes["engineLoadingOverlay.active"])
            assert.is_nil(writes["engineLoadingBar.percentage"])
            assert.is_nil(writes["engineLoadingTitle.text"])
            -- the next session is the overlay's again
            Loading.begin("seekers", { "Red" })
            assert.are.equal("true", writes["engineLoadingOverlay.active"])
            Loading.cancel()
        end
    )

    it("H4. a Decks session taking over from an overlay session still up hides the overlay", function()
        Loading.begin("engine", { "ui" })
        assert.are.equal("true", writes["engineLoadingOverlay.active"])
        Loading.begin("decks", { "Red" }, "decks")
        assert.are.equal("false", writes["engineLoadingOverlay.active"])
        Loading.cancel()
    end)

    it("H2. reset takes the panel down and forgets the halves", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.reset()
        assert.are.equal("false", writes["engineDecksPanel.active"])
        assert.is_nil(DecksUI.stage)
        assert.is_nil(next(DecksUI.sides))
        assert.is_false(onConfirmDecks())
    end)
end)

-- =========================================================================
-- S351 fix round (REVIEW_UI): U4 roles, U8 the Hard style before Start, U13 the agent-only hook and the planning
-- hint, U17 Start's colour gate, U18 the Seeker back after a custom switch, U19 a private refusal, U23 LOAD's race
-- and timeout, U25 / U29 the status line, U26 the failsafe's way on, U27 repaints write only what changed.
-- =========================================================================

local function import_from(key, seeker_key)
    local cv = DeckBuild.lists_for(key).community[1]
    return {
        seeker_name = DECK_LISTS[seeker_key or key].seeker,
        seeker_key = seeker_key or key,
        cards = DeckBuild.copy_cards(cv.cards),
        unknown = {},
        faces = {},
    }
end

describe("S351 R: a half's role is read again (U4)", function()
    before_each(function()
        _tts_mock.wait_reset()
    end)

    it("R1. both seats handed to the bot while the screen is up: the decks are confirmed at once", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_nil(confirmed)
        State.bot_players = { player1 = true, player2 = true }
        assert.is_true(DecksUI.repaint())
        assert.are.equal("bot", DecksUI.sides.red.role)
        assert.is_truthy(confirmed)
        assert.are.equal("loading", DecksUI.stage)
    end)

    it("R2. online, Blue's seat given to the bot by the toggle: its half is Red's to set; Red readies again", function()
        State.hot_seat = false
        DecksUI.open({ red = "sigrith", blue = "polinore" })
        DecksUI.click_ready("red", "Red")
        assert.is_true(DecksUI.sides.red.ready)
        -- (a scripted toggle: no Player, the session owner's driver)
        onBotSeatToggle(nil)
        assert.is_true(State.is_bot("player2"))
        assert.are.equal("bot", DecksUI.sides.blue.role)
        assert.are.equal("false", writes["engineDecksReady_Blue.active"])
        assert.is_false(DecksUI.sides.red.ready)
        assert.is_nil(confirmed)
        assert.is_true(DecksUI.click_icon("blue", 2, "Red"))
        assert.is_true(DecksUI.click_ready("red", "Red"))
        assert.are.equal("community", confirmed.blue.kind)
    end)

    it("R3. a half that becomes a bot drops its Custom pick; a click on a stale role map repaints first", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("blue", "custom")
        State.bot_players = { player2 = true }
        assert.is_true(DecksUI.roles_changed())
        DecksUI.repaint()
        assert.are.equal("official", DecksUI.sides.blue.choice)
        -- back to a human, then to the bot again with nobody repainting
        State.bot_players = {}
        DecksUI.repaint()
        DecksUI.choose("blue", "custom")
        State.bot_players = { player2 = true }
        -- nobody repainted: Red's click reads the roles again before it is judged
        assert.is_true(DecksUI.click_icon("blue", 2, "Red"))
        assert.are.equal("bot", DecksUI.sides.blue.role)
        assert.are.equal("community", DecksUI.choice_of("blue").kind)
        assert.is_false(DecksUI.roles_changed())
    end)

    it("R4. the seat map callback repaints on a role change even when online-ness did not flip", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        State.bot_players = { player2 = true }
        Bridge.refresh_hot_seat = function() end
        onPlayerChangeColor("Blue")
        assert.are.equal("bot", DecksUI.sides.blue.role)
    end)
end)

describe("S351 S: the Hard opponent's style before Start (U8, U13)", function()
    local sent, settled

    before_each(function()
        _tts_mock.wait_reset()
        sent = {}
        settled = nil
        rawset(_G, "AgentLink", rawget(_G, "AgentLink") or {})
        _G.AgentLink.on_hard_style_ready = function(style)
            -- (a call with no style, as a bot half would make, is counted too)
            sent[#sent + 1] = style or "(no style)"
            return true
        end
        _G.AgentLink.setup_settled = nil
        _G.AgentLink.planning_wanted = nil
    end)

    after_each(function()
        _G.AgentLink.setup_settled = nil
        _G.AgentLink.planning_wanted = nil
    end)

    local function to_loading_vs_agent()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        -- (AMENDED S419: Vorendal's Male Lab pick with the Strategist, its default: Thundersteps' pick is greyed)
        DecksUI.open({ red = "sigrith", blue = "vorendal" })
        DecksUI.click_icon("blue", 3, "Red")
        DecksUI.click_ready("red", "Red")
        State.set_pending_decision({
            type = "setup_ready",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
    end

    it("S1. an Easy / Normal bot half posts no style, paired link or not", function()
        State.bot_players = { player2 = true }
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.click_ready("red", "Red")
        assert.is_truthy(confirmed)
        assert.are.same({}, sent)
    end)

    it("S2. Start waits while the connector has not taken the style, then shows", function()
        _G.AgentLink.setup_settled = function()
            return settled or "pending"
        end
        to_loading_vs_agent()
        -- (AMENDED S407: the second style is the Strategist (Male Lab), key "malelab")
        assert.are.same({ "malelab" }, sent)
        assert.is_true(DecksUI.show_start())
        assert.are.equal("false", writes["engineDecksStartBtn.active"])
        assert.is_truthy(writes["engineDecksLoadHint.text"]:find("Waiting for the connector", 1, true))
        assert.is_false(DecksUI.click_start("Red"))
        assert.are.equal("setup_ready", State.pending_decision.type)
        settled = "ok"
        _tts_mock.wait_settle()
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.are.equal("The table is ready.", writes["engineDecksLoadHint.text"])
        assert.is_true(DecksUI.click_start("Red"))
    end)

    it("S3. no answer in time: Start comes anyway and says the style was not taken", function()
        _G.AgentLink.setup_settled = function()
            return "pending"
        end
        to_loading_vs_agent()
        DecksUI.show_start()
        assert.are.equal("false", writes["engineDecksStartBtn.active"])
        _tts_mock.wait_timeout()
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.is_truthy(writes["engineDecksLoadHint.text"]:find("did not take the opponent's style", 1, true))
        assert.is_true(DecksUI.click_start(nil))
    end)

    it("S4. a style the connector refused, or a hook that sent nothing, is said on the Start screen", function()
        _G.AgentLink.setup_settled = function()
            return "failed", "old connector"
        end
        to_loading_vs_agent()
        DecksUI.show_start()
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.is_truthy(writes["engineDecksLoadHint.text"]:find("did not take", 1, true))
        -- an AgentLink without setup_settled: the hook's own false answer counts
        _G.AgentLink.setup_settled = nil
        _G.AgentLink.on_hard_style_ready = function()
            return false
        end
        DecksUI.reset()
        record()
        to_loading_vs_agent()
        assert.is_false(DecksUI.style_sent)
        DecksUI.show_start()
        assert.is_truthy(writes["engineDecksLoadHint.text"]:find("did not take", 1, true))
    end)

    it("S6. N3: after the failsafe took the panel down, the HUD's Start the Game waits for the style too", function()
        _G.AgentLink.setup_settled = function()
            return settled or "pending"
        end
        to_loading_vs_agent()
        -- the failsafe: the panel goes, the board shows (DecksUI.on_load_timeout -> Setup.reveal_board)
        DecksUI.close()
        State.decks_stage = "done"
        UI_Decision.show(State.pending_decision)
        assert.are.equal("false", writes["enginePromptBtn1.active"])
        assert.is_truthy(tostring(writes["enginePromptText.text"]):find("Waiting for the connector", 1, true))
        assert.are.equal(1, _tts_mock.wait_pending(), "one wait, armed on the style (with its 20 s window)")
        assert.are.equal(0, _tts_mock.wait_settle(), "still pending: nothing fires")
        assert.are.equal("false", writes["enginePromptBtn1.active"])
        onDecisionBtn1({ color = "Red" })
        assert.are.equal("setup_ready", State.pending_decision and State.pending_decision.type, "held")
        settled = "ok"
        _tts_mock.wait_settle()
        assert.are.equal("true", writes["enginePromptBtn1.active"])
        assert.are.equal("Start the Game", writes["enginePromptBtn1.text"])
        onDecisionBtn1({ color = "Red" })
        assert.is_nil(State.pending_decision, "Start answered once the style was taken")
    end)

    it("S7. N3: no answer in time: the HUD's Start comes anyway", function()
        _G.AgentLink.setup_settled = function()
            return "pending"
        end
        to_loading_vs_agent()
        DecksUI.close()
        State.decks_stage = "done"
        UI_Decision.show(State.pending_decision)
        assert.are.equal("false", writes["enginePromptBtn1.active"])
        _tts_mock.wait_timeout()
        assert.are.equal("true", writes["enginePromptBtn1.active"])
        onDecisionBtn1({ color = "Red" })
        assert.is_nil(State.pending_decision)
    end)

    it("S5. the planning hint shows only when the agent will plan after Start", function()
        State.bot_players = { player2 = true }
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        onConfirmDecks()
        _G.AgentLink.planning_wanted = function()
            return false
        end
        DecksUI.show_start()
        assert.are.equal("The table is ready.", writes["engineDecksLoadHint.text"])
        _G.AgentLink.planning_wanted = function()
            return true
        end
        DecksUI.show_start()
        assert.are.equal(
            "The table is ready. After Start the agent prepares its game plan.",
            writes["engineDecksLoadHint.text"]
        )
    end)
end)

describe("S351 T: Start, the custom switch, the status line (U17, U18, U19, U25, U29)", function()
    before_each(function()
        _tts_mock.wait_reset()
    end)

    local function pending_start()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        onConfirmDecks()
        DecksUI.show_start()
        State.set_pending_decision({
            type = "setup_ready",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
    end

    it("T1. online a spectator cannot start the game; either seat, or a script, can", function()
        State.hot_seat = false
        pending_start()
        assert.is_false(DecksUI.click_start("Grey"))
        assert.is_false(DecksUI.click_start("White"))
        assert.are.equal("setup_ready", State.pending_decision.type)
        assert.is_true(DecksUI.click_start("Blue"))
        pending_start()
        assert.is_true(DecksUI.click_start(nil))
        -- hot seat: anyone at the table
        State.hot_seat = true
        pending_start()
        assert.is_true(DecksUI.click_start("Grey"))
    end)

    it(
        "T2. after a custom deck switched the Seeker, Official brings the picked Seeker back; Custom the deck's",
        function()
            DecksUI.open({ red = "sigrith", blue = "thundersteps" })
            DecksUI.choose("red", "custom")
            assert.is_true(DecksUI.apply_import("red", import_from("griza")))
            assert.are.equal("griza", DecksUI.sides.red.seeker)
            assert.is_true(DecksUI.choose("red", "official"))
            assert.are.equal("sigrith", DecksUI.sides.red.seeker)
            assert.are.equal("engineSeekerPortrait_sigrith", writes["engineDecksPortrait_Red.image"])
            assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("Seeker back to Sigrith", 1, true))
            local c = DecksUI.choice_of("red")
            assert.are.equal("sigrith", c.seeker)
            assert.are.same(DeckBuild.lists_for("sigrith").official.cards, c.cards)
            -- Sigrith has no community list: Malediction Stats stays greyed for her, though Griza has one
            assert.is_true(DecksUI.choose("red", "custom"))
            assert.are.equal("griza", DecksUI.sides.red.seeker)
            assert.is_false(DecksUI.choose("red", "mstats"))
            assert.are.equal("griza", DecksUI.sides.red.seeker)
            onConfirmDecks()
            assert.are.equal("griza", confirmed.red.seeker)
            assert.are.equal("custom", confirmed.red.kind)
        end
    )

    it("T2b. N1: a half that turns bot drops its custom deck AND gets the picked Seeker back", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("blue", "custom")
        assert.is_true(DecksUI.apply_import("blue", import_from("griza")))
        assert.are.equal("griza", DecksUI.sides.blue.seeker)
        State.bot_players = { player2 = true }
        DecksUI.repaint()
        State.bot_players = {}
        local s = DecksUI.sides.blue
        assert.are.equal("bot", s.role)
        assert.are.equal("official", s.choice)
        assert.are.equal("thundersteps", s.seeker, "the Seeker picked on the Seeker panel")
        local c = DecksUI.choice_of("blue")
        assert.are.equal("thundersteps", c.seeker)
        assert.are.same(DeckBuild.lists_for("thundersteps").official.cards, c.cards)
        assert.are.equal("engineSeekerPortrait_thundersteps", writes["engineDecksPortrait_Blue.image"])
    end)

    it(
        "T3. online a refusal's reason (the private deck's cards) goes to its owner's chat, not the status line",
        function()
            State.hot_seat = false
            local told = {}
            Bridge.tell = function(who, msg)
                told[#told + 1] = { who = who, msg = msg }
                return true
            end
            DecksUI.open({ red = "sigrith", blue = "thundersteps" })
            DecksUI.choose("red", "custom")
            local bad = import_from("griza")
            bad.unknown = { "Secret Tech Card" }
            assert.is_false(DecksUI.apply_import("red", bad))
            local line = writes["engineDecksStatus_Red.text"]
            assert.is_falsy(line:find("Secret Tech Card", 1, true), line)
            assert.is_truthy(line:find("refused", 1, true))
            assert.are.equal(1, #told)
            assert.are.equal("Red", told[1].who)
            assert.is_truthy(told[1].msg:find("Secret Tech Card", 1, true))
            -- hot seat: the line itself says why
            State.hot_seat = true
            assert.is_false(DecksUI.apply_import("red", bad))
            assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("Secret Tech Card", 1, true))
        end
    )

    it("T4. the status line wraps over two lines, and no line is longer than two lines hold", function()
        local tag = DecksUI.get_xml():match('<Text id="engineDecksStatus_Red"[^>]*>')
        assert.is_truthy(tag:find('horizontalOverflow="Wrap"', 1, true))
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        local bad = import_from("griza")
        bad.unknown = {}
        for i = 1, 30 do
            bad.unknown[i] = "A Very Long Unknown Card Name Number " .. i
        end
        DecksUI.apply_import("red", bad)
        -- (150: two lines of the 530 px status line at 12 px)
        assert.is_true(#writes["engineDecksStatus_Red.text"] <= 150)
        Setup.confirm_decks = function()
            return false, string.rep("a reason that goes on and on ", 20)
        end
        onConfirmDecks()
        assert.is_true(#writes["engineDecksStatus_Red.text"] <= 150)
    end)

    it("T5. names from an import lose rich-text brackets on the status line", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        local bad = import_from("griza")
        bad.unknown = { "<size=300>X</size>" }
        DecksUI.apply_import("red", bad)
        local line = writes["engineDecksStatus_Red.text"]
        assert.is_falsy(line:find("[<>]"), line)
        assert.is_truthy(line:find("size=300", 1, true))
        bad = import_from("griza")
        bad.seeker_key, bad.seeker_name = nil, "<b>Nobody</b>"
        DecksUI.apply_import("red", bad)
        assert.is_falsy(writes["engineDecksStatus_Red.text"]:find("[<>]"))
    end)
end)

describe("S351 L: LOAD's race and its timeout (U23)", function()
    before_each(function()
        _tts_mock.wait_reset()
    end)

    it("L1. two LOADs: only the latest reply is used, whichever comes last", function()
        local cbs = {}
        DeckBuild.fetch_import = function(_, f)
            cbs[#cbs + 1] = f
            return true
        end
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/1/tts")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/2/tts")
        cbs[2](import_from("thundersteps"))
        assert.are.equal("thundersteps", DecksUI.sides.red.seeker)
        -- the first link's reply, slower, comes after: nothing changes
        cbs[1](import_from("griza"))
        assert.are.equal("thundersteps", DecksUI.sides.red.seeker)
    end)

    it("L2. a LOAD with no reply says the deck could not be read; a reply after that changes nothing", function()
        local cb
        DeckBuild.fetch_import = function(_, f)
            cb = f
            return true
        end
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/1/tts")
        assert.are.equal("Reading the deck...", writes["engineDecksStatus_Red.text"])
        _tts_mock.wait_timeout()
        -- (S355: the line now also says where TTS 2.0's network permission is allowed)
        assert.are.equal(DecksUI.TIMEOUT_LINE, writes["engineDecksStatus_Red.text"])
        cb(import_from("griza"))
        assert.are.equal("sigrith", DecksUI.sides.red.seeker)
        assert.is_nil(DecksUI.sides.red.custom)
    end)

    it("L3. a reply in time is used and its timeout says nothing", function()
        local cb
        DeckBuild.fetch_import = function(_, f)
            cb = f
            return true
        end
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/1/tts")
        cb(import_from("griza"))
        _tts_mock.wait_timeout()
        assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("Custom deck loaded", 1, true))
    end)
end)

describe("S351 W: the failsafe's way on, a card the spawn data lacks, repaint writes (U26, U27)", function()
    before_each(function()
        _tts_mock.wait_reset()
    end)

    it("W1. the failsafe with the decks in place shows Start; without, it unlocks the board and says where", function()
        local said = {}
        _G.printToAll = function(msg)
            said[#said + 1] = msg
        end
        local revealed = 0
        local saved_reveal = Setup.reveal_board
        Setup.reveal_board = function()
            revealed = revealed + 1
            DecksUI.close()
        end
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        onConfirmDecks()
        State.set_pending_decision({
            type = "setup_ready",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
        DecksUI.on_load_timeout()
        assert.are.equal(0, revealed)
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        State.pending_decision = nil
        DecksUI.reset()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        onConfirmDecks()
        DecksUI.on_load_timeout()
        assert.are.equal(1, revealed)
        assert.are.equal(DecksUI.TIMEOUT_WAY_ON, said[#said])
        Setup.reveal_board = saved_reveal
    end)

    it("W2. a late setup_ready the panel cannot show falls back to the HUD's own Start prompt", function()
        State.decks_stage = "loading"
        DecksUI.reset()
        UI_Decision.show({ type = "setup_ready", player_key = "player1", context = {}, callback = function() end })
        assert.are.equal("true", writes["enginePrompt.active"])
        State.decks_stage = nil
    end)

    it("W3. a card the card data knows but the spawn data lacks is built from its imported picture", function()
        local cards = DeckBuild.copy_cards(DeckBuild.lists_for("griza").community[1].cards)
        local name = next(cards)
        local row = CARD_SPAWN_DB[name]
        CARD_SPAWN_DB[name] = nil
        local res = import_from("griza")
        res.faces = { [name] = "https://malediction.gg/wp-content/uploads/cards/x.png" }
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        local ok = DecksUI.apply_import("red", res)
        onConfirmDecks()
        CARD_SPAWN_DB[name] = row
        assert.is_true(ok)
        assert.are.equal(res.faces[name], confirmed.red.faces[name])
        CARD_SPAWN_DB[name] = nil
        local data = DeckBuild.deck_object_data(confirmed.red.cards, { faces = confirmed.red.faces })
        CARD_SPAWN_DB[name] = row
        assert.is_table(data)
        local found = false
        for _, co in ipairs(data.ContainedObjects) do
            if co.Nickname == name then
                found = true
                assert.are.equal(res.faces[name], co.CustomDeck[tostring(math.floor(co.CardID / 100))].FaceURL)
            end
        end
        assert.is_true(found)
    end)

    it(
        "W4. a bot half's change repaints the human half's footer only; a repaint with no change writes nothing",
        function()
            local n_red = 0
            local total = 0
            rawset(UI, "setAttribute", function(id, attr, value)
                writes[id .. "." .. attr] = value
                total = total + 1
                if tostring(id):find("_Red", 1, true) then
                    n_red = n_red + 1
                end
            end)
            State.bot_players = { player2 = true }
            DecksUI.open({ red = "sigrith", blue = "polinore" })
            n_red, total = 0, 0
            local painted = {}
            local real_paint_side = DecksUI.paint_side
            DecksUI.paint_side = function(side)
                painted[#painted + 1] = side
                return real_paint_side(side)
            end
            DecksUI.click_icon("blue", 2, "Red")
            DecksUI.paint_side = real_paint_side
            assert.are.same({ "blue" }, painted)
            assert.is_true(n_red <= 3, "Red half writes: " .. n_red)
            total = 0
            DecksUI.repaint()
            assert.are.equal(0, total)
        end
    )
end)
