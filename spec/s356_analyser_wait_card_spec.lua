-- S356: the Deck Analyser's custom LOAD waiting on TTS 2.0's Permissions prompt (lua/analyser_ui.lua). The same
-- behaviour as the Decks screen's wait card (S355 C, spec/s355_decks_live_fixes_spec.lua): TTS holds a mod's first
-- request to malediction.gg until the HOST allows it in the game's own Permissions panel (bottom left), which TTS
-- draws UNDER the mod's XmlUI, so the full-size analyser panel covered its Allow buttons. After
-- AnalyserUI.PERMISSION_HINT_S without a reply the analyser panel goes and a small wait card says where to allow it.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.card_id_map_overrides")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")
require("lua.data.card_spawn_db")
require("lua.data.deck_lists")
require("lua.deck_build")
require("lua.decks_ui")
require("lua.analyser_ui")

local A = AnalyserUI

-- AMENDED S416 (owner, 2026-12-30): the analysis and the counter start on "Analyse deck & build counter"
-- (A.analyse), no longer on every change of your deck. These tests press it after each change of the deck in use
-- (A._deck_changed), which is what the screen did by itself before; the button's own flow is s416's.
local s416_deck_changed = A._deck_changed
local function s416_press_after_change()
    A._deck_changed = function()
        s416_deck_changed()
        A.analyse(nil)
    end
end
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

local cbs
local probes

-- AMENDED S410 (owner, 2026-12-30): the card shows only while the deck builder's permission is pending, which a probe
-- (DeckBuild.probe, sent when the Workshop opens on its link import) finds out; so here the probe is held unanswered
-- (the permission pending) unless a test answers it. With the probe known pending a LOAD shows the card at once, and
-- no timeout counts until the address answers. The new behaviour's own cases: spec/s410_permission_notice_spec.lua.
before_each(function()
    s416_press_after_change() -- AMENDED S416
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    A.close(true)
    A.sides = {}
    _tts_mock.wait_reset()
    _tts_mock.wait_time_defer(true)
    cbs = {}
    probes = {}
    DeckBuild.forget_hosts()
    _G.WebRequest = {
        get = function(url, f)
            probes[#probes + 1] = { url = url, cb = f }
        end,
    }
    DeckBuild.fetch_import = function(_, f)
        cbs[#cbs + 1] = f
        return true
    end
    record()
end)

after_each(function()
    A._deck_changed = s416_deck_changed -- AMENDED S416
    A.close(true)
    A.sides = {}
    DeckBuild.forget_hosts()
    _tts_mock.restore()
end)

local function open_and_load(color)
    A.open(color or "Red")
    A.choose("mine", "custom", color or "Red")
    record()
    return A.load_url(color or "Red", "https://malediction.gg/deck/1/tts")
end

local function card_up()
    return writes["engineAnalyserWait.active"] == "true" and writes["engineAnalyserPanel.active"] == "false"
end

local function panel_back()
    return writes["engineAnalyserWait.active"] == "false" and writes["engineAnalyserPanel.active"] == "true"
end

local function status()
    return writes["engineAnalyserStatus_Mine.text"]
end

describe("S356 W: the analyser's LOAD waiting on TTS's Permissions prompt", function()
    it("W0. the card is declared hidden, beside the analyser panel, as the Decks card: size, texts, Back", function()
        local xml = A.get_xml()
        local tag = xml:match('<Panel id="engineAnalyserWait"[^>]*>')
        assert.is_truthy(tag)
        assert.are.equal("false", attr(tag, "active"))
        assert.are.equal("MiddleCenter", attr(tag, "rectAlignment"))
        assert.are.equal("560", attr(tag, "width"))
        -- AMENDED S410: 260 high (the note says why and what is sent)
        assert.are.equal("260", attr(tag, "height"))
        assert.is_nil(attr(tag, "visibility"))
        -- not inside the analyser panel (it shows while that panel is hidden): main.lua concatenates A.get_xml()
        -- at the engine document's top level, so depth 0 here is a sibling there
        local wait_at = xml:find('<Panel id="engineAnalyserWait"', 1, true)
        assert.is_truthy(xml:find('<Panel id="engineAnalyserPanel"', 1, true) < wait_at)
        local depth = 0
        for slash, rest in xml:sub(1, wait_at - 1):gmatch("<(/?)Panel([^>]*)>") do
            if slash == "/" then
                depth = depth - 1
            elseif rest:sub(-1) ~= "/" then
                depth = depth + 1
            end
        end
        assert.are.equal(0, depth, "the wait card is declared inside the analyser panel")
        local back = xml:match('<Button id="engineAnalyserWaitBack"[^>]*>')
        -- AMENDED S383: the screen is the Deck Workshop to players (was "Back to analyser")
        assert.are.equal("Back to workshop", attr(back, "text"))
        assert.are.equal("onAnalyserWaitBack", attr(back, "onClick"))
        assert.are.equal("function", type(_G.onAnalyserWaitBack))
        -- the Decks card's texts and geometry, element by element
        local dxml = DecksUI.get_xml()
        assert.are.equal(
            (dxml:match('<Panel id="engineDecksWait"[^>]*>'):gsub("engineDecksWait", "engineAnalyserWait")),
            tag
        )
        for _, part in ipairs({ "Title", "Line", "Note" }) do
            local mine = xml:match('<Text id="engineAnalyserWait' .. part .. '"[^>]*>')
            local theirs = dxml:match('<Text id="engineDecksWait' .. part .. '"[^>]*>')
            assert.is_truthy(mine, part)
            assert.are.equal(theirs:gsub("engineDecksWait", "engineAnalyserWait"), mine, part)
        end
        -- AMENDED S410: "Permission needed"
        assert.are.equal("Permission needed", attr(xml:match('<Text id="engineAnalyserWaitTitle"[^>]*>'), "text"))
        -- AMENDED S410 (owner, "Drop the host"): declared with the solo line; the host is named at show time online
        assert.are.equal(
            "Open Permissions (bottom left) and click Allow for This Mod.",
            attr(xml:match('<Text id="engineAnalyserWaitLine"[^>]*>'), "text")
        )
        -- nothing of the Decks screen left in the card
        assert.is_nil(xml:sub(wait_at):find("Decks", 1, true))
    end)

    -- AMENDED S410: 1.5 s (was 3), counted from the open (the probe); a LOAD while the probe is pending: at once
    it(
        "W1. after PERMISSION_HINT_S (1.5 s, the Decks screen's) with no reply the panel goes and the card shows",
        function()
            assert.are.equal(DecksUI.PERMISSION_HINT_S, A.PERMISSION_HINT_S)
            assert.are.equal(1.5, A.PERMISSION_HINT_S)
            A.open("Red")
            assert.is_nil(writes["engineAnalyserWait.active"])
            assert.are.equal(1, _tts_mock.wait_time_pending())
            assert.are.equal(A.PERMISSION_HINT_S, _tts_mock.wait_time_seconds(1))
            _tts_mock.wait_time_step()
            assert.is_true(card_up())
            assert.is_nil(writes["engineAnalyserWait.visibility"])
            assert.is_nil(writes["engineAnalyserPanel.visibility"])
            _G.onAnalyserWaitBack({ color = "Red" })
            record()
            assert.is_true(A.load_url("Red", "https://malediction.gg/deck/1/tts"))
            assert.is_true(card_up())
        end
    )

    -- AMENDED S410: the probe's answer before the 1.5 s (the address allowed): no card, for the probe or a LOAD
    it("W1b. a reply before the 1.5 s: the card never shows", function()
        A.open("Red")
        probes[1].cb({ response_code = 404, text = "" })
        A.load_url("Red", "https://malediction.gg/deck/1/tts")
        _tts_mock.wait_time_step()
        cbs[1](import_of("griza"))
        _tts_mock.wait_time_step()
        assert.are_not.equal("true", writes["engineAnalyserWait.active"])
        assert.are_not.equal("false", writes["engineAnalyserPanel.active"])
        assert.are.equal("griza", A.sides.mine.seeker)
    end)

    it("W2. a reply (used, or refused) hides the card and brings the analyser back with its status line", function()
        open_and_load()
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        cbs[1](import_of("griza"))
        assert.is_true(panel_back())
        assert.is_truthy(status():find("Custom deck loaded", 1, true))
        -- a refusal too
        record()
        A.load_url("Red", "https://malediction.gg/deck/2/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        cbs[2](nil, "the deck builder did not answer (404)")
        assert.is_true(panel_back())
        assert.is_truthy(status():find("404", 1, true))
    end)

    -- AMENDED S410: no timeout counts while the permission is pending; it counts from the address's answer
    it("W2b. the 20 s timeout counts from the address's answer, in the Decks screen's words", function()
        open_and_load()
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        _tts_mock.wait_timeout()
        assert.is_true(card_up())
        assert.are.equal("Reading the deck...", status())
        probes[1].cb({ response_code = 200, text = "[]" })
        assert.is_true(panel_back())
        _tts_mock.wait_timeout()
        assert.are.equal(DecksUI.TIMEOUT_LINE, status())
        assert.is_truthy(status():find("did not answer in 20 s", 1, true))
        assert.is_truthy(status():find("then press LOAD again.", 1, true))
        -- a late reply after the timeout changes nothing
        cbs[1](import_of("griza"))
        -- AMENDED 2026-12-28 (owner): no deck before a load (S391), so still none
        assert.is_nil(A.sides.mine.seeker)
    end)

    it("W2c. Back to analyser: the card goes and the analyser is back at once; the request still answers", function()
        open_and_load()
        _tts_mock.wait_time_step()
        _G.onAnalyserWaitBack({ color = "Red" })
        assert.is_true(panel_back())
        assert.are.equal("Reading the deck...", status())
        record()
        cbs[1](import_of("griza"))
        assert.are.equal("griza", A.sides.mine.seeker)
        assert.are.equal("custom", A.choice_of("mine").kind)
        -- the card is not put back by the reply
        assert.are_not.equal("true", writes["engineAnalyserWait.active"])
    end)

    it("W2d. a superseded LOAD's slow reply changes nothing and leaves the live request's card up", function()
        A.open("Red")
        A.choose("mine", "custom")
        A.load_url("Red", "https://malediction.gg/deck/1/tts")
        A.load_url("Red", "https://malediction.gg/deck/2/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        record()
        cbs[1](import_of("griza"))
        -- AMENDED 2026-12-28 (owner): no deck before a load (S391), so still none
        assert.is_nil(A.sides.mine.seeker)
        assert.is_nil(writes["engineAnalyserWait.active"])
        assert.is_nil(writes["engineAnalyserPanel.active"])
        -- the live reply is used and brings the analyser back
        cbs[2](import_of("thundersteps"))
        assert.are.equal("thundersteps", A.sides.mine.seeker)
        assert.is_true(panel_back())
    end)

    -- AMENDED S410: the LOADs' own timers run for an address the probe did not ask about (another site); the probe
    -- (malediction.gg) is answered first, so only the two LOAD timers are left
    it("W2e. stale 1.5 s timers of answered or superseded LOADs never show the card", function()
        A.open("Red")
        probes[1].cb({ response_code = 200, text = "[]" })
        _tts_mock.wait_time_step()
        A.choose("mine", "custom")
        A.load_url("Red", "https://decks.example.org/deck/1.json")
        A.load_url("Red", "https://decks.example.org/deck/2.json")
        -- the live LOAD is answered before its 3 s; the first one was superseded: both timers are stale
        cbs[2](import_of("griza"))
        cbs[1](import_of("thundersteps"))
        record()
        assert.are.equal(2, _tts_mock.wait_time_pending())
        _tts_mock.wait_time_step()
        assert.is_nil(writes["engineAnalyserWait.active"])
        assert.is_nil(writes["engineAnalyserPanel.active"])
        assert.are.equal("griza", A.sides.mine.seeker)
    end)

    -- AMENDED 2026-12-28 (owner): your column has no Seeker change any more (S391); the change while the card is up
    -- is now a switch to the Build here mock, which leaves the LOAD alone (the reply is still used)
    it("W2f. the card never sticks: a switch to the mock while it is up, then the reply or the timeout", function()
        for _, finish in ipairs({ "reply", "timeout" }) do
            cbs = {}
            open_and_load()
            _tts_mock.wait_time_step()
            assert.is_true(card_up(), finish)
            assert.is_true(A.set_mode("build"))
            if finish == "reply" then
                cbs[1](import_of("griza"))
            else
                -- AMENDED S410: the timeout counts once the address has answered
                probes[1].cb({ response_code = 200, text = "[]" })
                _tts_mock.wait_timeout()
            end
            assert.is_true(panel_back(), finish)
            assert.are.equal((finish == "reply") and "griza" or nil, A.sides.mine.seeker, finish)
            assert.is_nil(A._wait_for, finish)
            A.close(true)
            -- AMENDED 2026-12-28 (owner): each pass starts with no deck loaded (S391)
            A.sides = {}
            _tts_mock.wait_reset()
            _tts_mock.wait_time_defer(true)
        end
    end)

    it("W3. the timeout line fits the analyser's status line (length cut and box, 0.5 em a character)", function()
        assert.is_true(#DecksUI.TIMEOUT_LINE <= DecksUI.STATUS_MAX)
        assert.are.equal(DecksUI.TIMEOUT_LINE, DecksUI.plain(DecksUI.TIMEOUT_LINE))
        local tag = A.get_xml():match('<Text id="engineAnalyserStatus_Mine"[^>]*>')
        local w, h, size = tonumber(attr(tag, "width")), tonumber(attr(tag, "height")), tonumber(attr(tag, "fontSize"))
        assert.are.equal("Wrap", attr(tag, "horizontalOverflow"))
        local lines = math.ceil(#DecksUI.TIMEOUT_LINE * 0.5 * size / w)
        -- a line of text at fontSize s takes about 1.3 s px
        assert.is_true(lines * 1.3 * size <= h, lines .. " lines in " .. h .. " px")
        -- and the box stays inside its column
        local y = tonumber(attr(tag, "offsetXY"):match("%-(%d+)$"))
        assert.is_true(y + h <= A.COL_H)
    end)

    it("W4. the card never stays up: a new LOAD, Back, close, a reopen", function()
        -- a new LOAD
        open_and_load()
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        record()
        -- AMENDED S410: a new LOAD while the permission is still pending takes the card over (it stays up)
        A.load_url("Red", "https://malediction.gg/deck/2/tts")
        assert.is_true(card_up())
        assert.is_true(A._wait_for == A._load)
        -- Back (onAnalyserBack) and close
        for _, take_down in ipairs({
            function()
                _G.onAnalyserBack()
            end,
            function()
                A.close(true)
            end,
        }) do
            open_and_load()
            _tts_mock.wait_time_step()
            assert.is_true(card_up())
            take_down()
            assert.are.equal("false", writes["engineAnalyserWait.active"])
            assert.are.equal("false", writes["engineAnalyserPanel.active"])
            assert.is_nil(A._wait_for)
            -- its timeout afterwards brings nothing back
            record()
            _tts_mock.wait_timeout()
            assert.is_nil(writes["engineAnalyserWait.active"])
            assert.is_nil(writes["engineAnalyserPanel.active"])
        end
        -- a reopen while the card is up (a scripted open)
        open_and_load()
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        A.open("Red")
        assert.are.equal("false", writes["engineAnalyserWait.active"])
        assert.are.equal("true", writes["engineAnalyserPanel.active"])
        assert.is_nil(A._wait_for)
    end)

    it("W4b. a reload: the card is declared hidden and the session state starts without it", function()
        assert.is_truthy(A.get_xml():find('<Panel id="engineAnalyserWait" active="false"', 1, true))
        assert.is_nil(A._wait_for)
    end)

    it("W5. while the card is up the enlarged card is hidden and a hover shows none", function()
        A.open("Red")
        -- AMENDED 2026-12-28 (owner): the counter column shows a deck once yours is loaded (S391)
        A.apply_import(import_of("griza"))
        _G.onAnalyserCardHover_Counter({ color = "Blue" }, nil, "engineAnalyserCard_Counter_1")
        -- AMENDED S386 (owner, second review): a hover only lifts the card; the full-size card comes on a click
        _G.onAnalyserCardClick_Counter({ color = "Blue" }, "-1", "engineAnalyserCard_Counter_1")
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
        A.choose("mine", "custom")
        A.load_url("Red", "https://malediction.gg/deck/1/tts")
        _tts_mock.wait_time_step()
        assert.are.equal("false", writes["engineAnalyserBig_All.active"])
        assert.is_false(A.hover("counter", "engineAnalyserCard_Counter_1", true, "Blue"))
        assert.are.equal("false", writes["engineAnalyserBig_All.active"])
        -- after Back the hover works again
        A.wait_back("Red")
        assert.is_true(A.hover("counter", "engineAnalyserCard_Counter_1", true, "Blue"))
    end)

    it("W6. Back to analyser online: a seated colour may, a spectator may not; a private deck's owner only", function()
        State.hot_seat = false
        open_and_load("Red")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        record()
        _G.onAnalyserWaitBack({ color = "White" })
        assert.is_nil(writes["engineAnalyserWait.active"])
        assert.is_false(A.wait_back("Grey"))
        -- the other seat may (no private deck yet: the column is everyone's, as its other handlers rule)
        assert.is_true(A.wait_back("Blue"))
        assert.is_true(panel_back())
        assert.is_false(A.wait_back("Red"), "nothing to go back from")
        -- Red's custom deck loaded: the column is Red's, and so is the card of Red's next LOAD
        cbs[1](import_of("griza"))
        assert.are.equal("Red", A.private_owner())
        A.load_url("Red", "https://malediction.gg/deck/2/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        record()
        assert.is_false(A.wait_back("Blue"))
        assert.is_nil(writes["engineAnalyserWait.active"])
        assert.is_true(A.wait_back("Red"))
        assert.is_true(panel_back())
        -- hot seat and a scripted call always may
        State.hot_seat = true
        A.load_url(nil, "https://malediction.gg/deck/3/tts")
        _tts_mock.wait_time_step()
        assert.is_true(A.wait_back(nil))
    end)
end)
