-- S384 (owner's review of the Decks screen recordings, item 5): the Hard opponent's play style is not a deck. Its
-- choice is a row of text pills headed "OPPONENT PLAY STYLE", with one description line for the chosen style; the
-- deck rows keep their round icon tabs, headed "DECK". The style the mod calls "official" (its key, and what the
-- connector is sent) is labelled "Base": "Official" read as the game authors' deck (lua/decks_ui.lua).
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
    it(
        "S1. the XML: three pills, a description line and a row header per half, declared hidden but the header",
        function()
            local xml = D.get_xml()
            for _, cap in ipairs({ "Red", "Blue" }) do
                for n = 1, 3 do
                    local tag = xml:match('<Button id="engineDecksStyle_' .. cap .. "_" .. n .. '"[^>]*>')
                    assert.is_truthy(tag, cap .. n)
                    assert.are.equal("false", attr(tag, "active"))
                    assert.are.equal("onDecksStyle_" .. cap .. "_" .. n, attr(tag, "onClick"))
                    assert.are.equal("function", type(_G["onDecksStyle_" .. cap .. "_" .. n]))
                end
                assert.are.equal(
                    "false",
                    attr(xml:match('<Text id="engineDecksStyleDesc_' .. cap .. '"[^>]*>'), "active")
                )
                assert.are.equal("DECK", attr(xml:match('<Text id="engineDecksRowHead_' .. cap .. '"[^>]*>'), "text"))
            end
        end
    )

    it("S2. the agent's half: OPPONENT PLAY STYLE pills Base / Strategist / Malediction Stats, no icon tabs", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        -- AMENDED S388: the header is a row above the pills now (one line), no longer a column beside them
        assert.are.equal("OPPONENT PLAY STYLE", writes["engineDecksRowHead_Blue.text"])
        assert.are.equal("DECK", writes["engineDecksRowHead_Red.text"])
        assert.are.equal("Base", writes["engineDecksStyle_Blue_1.text"])
        assert.are.equal("Strategist", writes["engineDecksStyle_Blue_2.text"])
        assert.are.equal("Malediction Stats", writes["engineDecksStyle_Blue_3.text"])
        for n = 1, 3 do
            assert.are.equal("true", writes["engineDecksStyle_Blue_" .. n .. ".active"])
            assert.are.equal("false", writes["engineDecksIconRing_Blue_" .. n .. ".active"])
            assert.are.equal("false", writes["engineDecksIconLabel_Blue_" .. n .. ".active"])
            -- the human half: icon tabs, no pills
            assert.are.equal("false", writes["engineDecksStyle_Red_" .. n .. ".active"])
            assert.are.equal("true", writes["engineDecksIconRing_Red_" .. n .. ".active"])
        end
        -- the chosen pill is the gold one; its description line shows
        assert.are.equal("#1A1410", writes["engineDecksStyle_Blue_1.textColor"])
        assert.are.equal("true", writes["engineDecksStyleDesc_Blue.active"])
        assert.are.equal(D.ICONS.style_official.desc, writes["engineDecksStyleDesc_Blue.text"])
        assert.is_truthy(D.ICONS.style_official.desc:find("base play style", 1, true))
        assert.are.equal("false", writes["engineDecksStyleDesc_Red.active"])
    end)

    it("S3. no style is called Official any more; the other names stay", function()
        assert.are.equal("Base", D.ICONS.style_official.line1)
        assert.are.equal("Strategist", D.ICONS.style_strategist.line1)
        assert.are.equal("Malediction Stats", D.ICONS.style_mstats.line1)
        for _, key in ipairs(D.STYLES) do
            assert.is_nil(D.ICONS[key].line1:find("Official", 1, true), key)
        end
    end)

    it("S4. a pill click picks the style; the key sent to the connector is unchanged (official)", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_true(D.click_style("blue", 2, "Red"))
        assert.are.equal(D.ICONS.style_strategist.desc, writes["engineDecksStyleDesc_Blue.text"])
        assert.are.equal("#1A1410", writes["engineDecksStyle_Blue_2.textColor"])
        assert.are_not.equal("#1A1410", writes["engineDecksStyle_Blue_1.textColor"])
        _G.onDecksStyle_Blue_1({ color = "Red" })
        onConfirmDecks()
        assert.are.equal("official", sent[1].style)
    end)

    it("S5. a Seeker with no community list: the Malediction Stats pill is greyed and inert", function()
        D.open({ red = "thundersteps", blue = "sigrith" })
        assert.are.equal(D.COLOR.dim, writes["engineDecksStyle_Blue_3.textColor"])
        assert.is_false(D.click_style("blue", 3, "Red"))
        assert.are.equal("official", D.sides.blue.style)
    end)

    it("S6. pills belong to an agent half only; online the human's colour clicks them", function()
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

    it("S7. every pill label fits its pill and every description its line (0.5 em a character)", function()
        local xml = D.get_xml()
        local pill = xml:match('<Button id="engineDecksStyle_Red_1"[^>]*>')
        local desc = xml:match('<Text id="engineDecksStyleDesc_Red"[^>]*>')
        for _, key in ipairs(D.STYLES) do
            local icon = D.ICONS[key]
            assert.is_true(#icon.line1 * 0.55 * tonumber(attr(pill, "fontSize")) <= tonumber(attr(pill, "width")))
            -- two lines at most
            assert.is_true(#icon.desc * 0.5 * tonumber(attr(desc, "fontSize")) <= 2 * tonumber(attr(desc, "width")))
        end
    end)
end)
