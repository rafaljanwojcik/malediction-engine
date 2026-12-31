-- S384 (owner's review of the Decks screen recordings, item 5): the Hard opponent's play style is not a deck. Its
-- choice is a row of text pills headed "OPPONENT PLAY STYLE", with one description line for the chosen style; the
-- deck rows keep their round icon tabs, headed "DECK". The style the mod calls "official" (its key, and what the
-- connector is sent) is labelled "Base": "Official" read as the game authors' deck (lua/decks_ui.lua).
-- AMENDED S407 (owner, 2026-12-29): the pills are gone. The styles (Base, Strategist (Male Lab), Strategist
-- (Malediction Stats)) are the agent half's round icons, each with its picture above a two-line label
-- (spec/s407_male_lab_spec.lua); the row header stays. AMENDED S407 round 5: the description line went too; the
-- chosen icon's credit badges show under the row instead (spec/s407_male_lab_spec.lua R).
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
local sent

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
    State.hot_seat = true
    State.bot_players = { player2 = true }
    State.remote_players = { player2 = true }
    record()
    Setup.confirm_decks = function()
        return true
    end
    sent = {}
    rawset(_G, "AgentLink", {
        on_hard_style_ready = function(style, seeker, deck)
            sent[#sent + 1] = { style = style, seeker = seeker, deck = deck }
            return true
        end,
    })
    D.reset()
end)

after_each(function()
    D.reset()
    _tts_mock.restore()
end)

describe("S384 S: the Hard opponent's play style", function()
    it("S1. the XML: no pills, no description line; a badge row and a row header per half, the row hidden", function()
        local xml = D.get_xml()
        for _, cap in ipairs({ "Red", "Blue" }) do
            assert.is_nil(xml:find('id="engineDecksStyle_' .. cap .. "_", 1, true))
            assert.is_nil(rawget(_G, "onDecksStyle_" .. cap .. "_1"))
            assert.is_nil(xml:find('id="engineDecksStyleDesc_' .. cap, 1, true))
            assert.are.equal("false", attr(xml:match('<Panel id="engineDecksBadges_' .. cap .. '"[^>]*>'), "active"))
            assert.are.equal("DECK", attr(xml:match('<Text id="engineDecksRowHead_' .. cap .. '"[^>]*>'), "text"))
        end
    end)

    -- AMENDED S419 (owner, 2026-12-30): the Hard half chooses its deck and its play style apart: "OPPONENT DECK" over
    -- its three deck icons, "PLAY STYLE" over Base and Strategist (spec/s419_deck_style_split_spec.lua); the badge
    -- row shows no Play style group any more
    it("S2. the agent's half: OPPONENT DECK and PLAY STYLE over its five icons, the chosen deck's badges", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("OPPONENT DECK", writes["engineDecksRowHead_Blue.text"])
        assert.are.equal("true", writes["engineDecksRowHead2_Blue.active"])
        assert.are.equal("DECK", writes["engineDecksRowHead_Red.text"])
        for n = 1, 3 do
            assert.are.equal("true", writes["engineDecksIconRing_Blue_" .. n .. ".active"])
            assert.are.equal("true", writes["engineDecksIconRing_Red_" .. n .. ".active"])
        end
        assert.are.equal("true", writes["engineDecksIconRing_Blue_5.active"])
        -- the half opens on the recommended pair (Thundersteps: its Malediction Stats list, the Strategist); then
        -- Base is picked, and the box deck on the human half
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_2.color"])
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_5.color"])
        assert.is_true(D.click_style("blue", 1, "Red"))
        assert.is_true(D.click_icon("red", 1, "Red"))
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_4.color"])
        assert.are.equal("true", writes["engineDecksBadges_Blue.active"])
        assert.are_not.equal("true", writes["engineDecksBadge_Blue_style_base.active"])
        assert.are.equal("true", writes["engineDecksBadge_Blue_deck_mstats.active"])
        -- (AMENDED S407 round 5: every half shows its chosen icon's badges, a human half too)
        assert.are.equal("true", writes["engineDecksBadge_Red_deck_box.active"])
    end)

    it("S3. no style is called Official; the key sent for Base stays official", function()
        for _, key in ipairs(D.STYLES) do
            assert.is_nil(D.ICONS[key].line1:find("Official", 1, true), key)
            assert.is_nil(D.ICONS[key].line2:find("Official", 1, true), key)
        end
        D.open({ red = "sigrith", blue = "thundersteps" })
        -- (AMENDED S419: the style is its own icon; Base on the Malediction Stats list)
        assert.is_true(D.click_style("blue", 1, "Red"))
        onConfirmDecks()
        assert.are.equal("official", sent[1].style)
    end)

    it("S6. styles belong to an agent half only; online the human's colour clicks them", function()
        State.bot_players = {}
        State.remote_players = {}
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_false(D.click_style("blue", 2, "Red"))
        D.reset()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        State.hot_seat = false
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_false(D.click_style("blue", 2, "Blue"))
        assert.is_true(D.click_style("blue", 2, "Red"))
    end)

    it("S7. every style label fits its label box (0.5 em a character)", function()
        local xml = D.get_xml()
        local label = xml:match('<Text id="engineDecksIconLabel_Red_1"[^>]*>')
        for _, key in ipairs(D.STYLES) do
            local icon = D.ICONS[key]
            for _, line in ipairs({ icon.line1, icon.line2 }) do
                assert.is_true(#line * 0.5 * tonumber(attr(label, "fontSize")) <= tonumber(attr(label, "width")), key)
            end
        end
    end)
end)
