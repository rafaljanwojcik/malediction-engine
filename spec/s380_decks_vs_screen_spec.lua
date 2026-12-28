-- S380 (owner's review of the Decks screen recordings, item 1): the loading bar and the Start button show over a
-- fighting-game "VS" matchup: the two chosen Seekers' portraits facing each other, Red on the left and Blue on the
-- right, dimmed behind the bar, with "VS" between them (lua/decks_ui.lua). XmlUI has no blur: the portraits are the
-- Seeker menu's own registered portrait assets (engineSeekerPortrait_<key>, 256 x 256), scaled up and tinted dark.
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

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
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

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    record()
    Setup.confirm_decks = function()
        return true
    end
    DecksUI.reset()
end)

after_each(function()
    DecksUI.reset()
    _tts_mock.restore()
end)

local function vs_of(cap)
    return writes["engineDecksVsImg_" .. cap .. ".image"], writes["engineDecksVsImg_" .. cap .. ".active"]
end

-- AMENDED (S387's 24 wide pictures are uploaded, Setup.VS_ART filled): a side shows its Seeker's wide picture and
-- hides the portrait; the portrait (this spec's subject) is the fallback, covered by taking a Seeker's entry out of
-- Setup.VS_ART inside a test and putting it back after. `shown(cap)` is the picture a side shows, whichever kind.
local function shown(cap)
    if writes["engineDecksVsArt_" .. cap .. ".active"] == "true" then
        return writes["engineDecksVsArt_" .. cap .. ".image"]
    end
    if writes["engineDecksVsImg_" .. cap .. ".active"] == "true" then
        return writes["engineDecksVsImg_" .. cap .. ".image"]
    end
    return nil
end

local saved_art = {}
local function without_art(key)
    saved_art[key] = Setup.VS_ART[key]
    Setup.VS_ART[key] = nil
end
after_each(function()
    for key, v in pairs(saved_art) do
        Setup.VS_ART[key] = v
    end
    saved_art = {}
end)

describe("S380 V: the VS matchup behind the loading bar", function()
    it("V1. the XML: inside the loading state, declared before the bar (so it draws under it), Red left", function()
        local xml = DecksUI.get_xml()
        local load_at = xml:find('<Panel id="engineDecksLoad"', 1, true)
        local bar_at = xml:find('<ProgressBar id="engineDecksLoadBar"', 1, true)
        -- AMENDED S387 (owner, second review): no "VS" letters any more (spec/s387_vs_wide_art_spec.lua)
        for _, id in ipairs({ "engineDecksVsImg_Red", "engineDecksVsImg_Blue" }) do
            local at = xml:find('id="' .. id .. '"', 1, true)
            assert.is_truthy(at, id)
            assert.is_true(load_at < at and at < bar_at, id .. " is not inside the loading state before the bar")
        end
        local red = xml:match('<Image id="engineDecksVsImg_Red"[^>]*>')
        local blue = xml:match('<Image id="engineDecksVsImg_Blue"[^>]*>')
        assert.are.equal("MiddleLeft", attr(red, "rectAlignment"))
        assert.are.equal("MiddleRight", attr(blue, "rectAlignment"))
        for _, tag in ipairs({ red, blue }) do
            assert.are.equal("false", attr(tag, "raycastTarget"))
            assert.are.equal("false", attr(tag, "active"))
            -- large: at least twice the Seeker menu's 76 px tile, and inside the panel's height
            local w, h = tonumber(attr(tag, "width")), tonumber(attr(tag, "height"))
            assert.is_true(w >= 400 and w == h and h <= DecksUI.PANEL_H - 100)
            -- dimmed: a tint with an alpha below full
            local a = tonumber(attr(tag, "color"):match("^#%x%x%x%x%x%x(%x%x)$"), 16)
            assert.is_true(a ~= nil and a < 255, "the portrait is not translucent")
        end
    end)

    it("V2. show_loading paints Red's Seeker on the left, Blue's on the right", function()
        DecksUI.show_loading("sigrith", "thundersteps")
        assert.are.equal("engineSeekerVs_sigrith_red", shown("Red"))
        assert.are.equal("engineSeekerVs_thundersteps_blue", shown("Blue"))
        assert.are.equal("false", select(2, vs_of("Red")))
        -- the portrait fallback
        without_art("sigrith")
        without_art("thundersteps")
        record()
        DecksUI.show_loading("sigrith", "thundersteps")
        local img, on = vs_of("Red")
        assert.are.equal("engineSeekerPortrait_sigrith", img)
        assert.are.equal("true", on)
        img, on = vs_of("Blue")
        assert.are.equal("engineSeekerPortrait_thundersteps", img)
        assert.are.equal("true", on)
    end)

    it("V3. a Seeker unknown or missing: that side's portrait is hidden, never a broken image", function()
        DecksUI.show_loading(nil, "auric")
        local _, on = vs_of("Red")
        assert.are.equal("false", on)
        assert.is_nil(shown("Red"))
        assert.are.equal("engineSeekerVs_auric_blue", shown("Blue"))
        DecksUI.show_loading("kar_mamok_not_a_key", "auric")
        assert.are.equal("false", select(2, vs_of("Red")))
        assert.is_nil(shown("Red"))
    end)

    it("V4. every Seeker of the menu has a registered portrait the VS screen can name", function()
        local known = {}
        for _, a in ipairs(Setup.faction_assets()) do
            known[a.name] = true
        end
        local n = 0
        for _, key in ipairs(Setup.seeker_keys()) do
            assert.is_true(known["engineSeekerPortrait_" .. key] == true, key)
            assert.are.equal("engineSeekerPortrait_" .. key, DecksUI.vs_image(key))
            n = n + 1
        end
        assert.is_true(n >= 12)
    end)

    it("V5. every flow reaches it: a friend game, against a bot, against the Hard opponent", function()
        local roles = {
            { bots = {}, remote = {} },
            { bots = { player2 = true }, remote = {} },
            { bots = { player2 = true }, remote = { player2 = true } },
        }
        rawset(_G, "AgentLink", rawget(_G, "AgentLink") or {})
        for i, r in ipairs(roles) do
            record()
            DecksUI.reset()
            State.bot_players = r.bots
            State.remote_players = r.remote
            DecksUI.open({ red = "griza", blue = "auric" })
            onConfirmDecks()
            assert.are.equal("engineSeekerVs_griza_red", shown("Red"), i)
            assert.are.equal("engineSeekerVs_auric_blue", shown("Blue"), i)
            -- and on the Start state, still
            DecksUI.show_start()
            assert.are.equal("engineSeekerVs_griza_red", shown("Red"), i)
        end
    end)

    it("V6. a custom deck that switched the Seeker shows the deck's Seeker, not the one picked", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        assert.is_true(DecksUI.apply_import("red", import_of("griza")))
        onConfirmDecks()
        assert.are.equal("engineSeekerVs_griza_red", shown("Red"))
    end)

    it("V7. a reload between Ready and Start: the matchup comes back from the seats' deck sources", function()
        State.players.player1.deck_source = { kind = "official", seeker = "morrida" }
        State.players.player2.deck_source = { kind = "official", seeker = "londriel" }
        State.pending_decision = { type = "setup_ready" }
        DecksUI.reopen_at_start()
        assert.are.equal("engineSeekerVs_morrida_red", shown("Red"))
        assert.are.equal("engineSeekerVs_londriel_blue", shown("Blue"))
        State.pending_decision = nil
    end)
end)
