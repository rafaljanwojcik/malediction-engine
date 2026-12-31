-- S355: three defects of the Decks screen found in a live TTS 2.0 test (lua/decks_ui.lua):
--   A. the link row's placeholder lost its first letter at the left edge (TTS draws it italic);
--   B. the Strategist label's second line was cut (its box was too narrow for "plans ahead, uses lookups");
--   C. a custom import waited on TTS 2.0's Permissions prompt, which the Decks panel covered: after
--      D.PERMISSION_HINT_S without a reply the panel goes and a small wait card says where to allow it.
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

local function import_from(key)
    local cv = DeckBuild.lists_for(key).community[1]
    return {
        seeker_name = DECK_LISTS[key].seeker,
        seeker_key = key,
        cards = DeckBuild.copy_cards(cv.cards),
        unknown = {},
        faces = {},
    }
end

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

describe("S355 A: the link row's placeholder", function()
    it("A1. starts with a capital, which TTS does not cut at the left edge (a leading space is trimmed)", function()
        for _, cap in ipairs({ "Red", "Blue" }) do
            local tag = DecksUI.get_xml():match('<InputField id="engineDecksUrl_' .. cap .. '"[^>]*>')
            local ph = attr(tag, "placeholder")
            assert.are.equal("Paste the deck builder JSON URL, then LOAD", ph, cap)
        end
    end)
end)

describe("S355 B: every icon label fits its box", function()
    -- The width estimate: a character is 0.5 em wide (6 px at the labels' 12 px). Measured live on the 140 px
    -- boxes: "their deck and strategy" (23 x 6 = 138) fitted, "plans ahead, uses lookups" (25 x 6 = 150) was cut.
    local EM = 0.5

    local function label_tags(cap)
        local xml = DecksUI.get_xml()
        local tags = {}
        for n = 1, DecksUI.ICON_SLOTS do
            tags[n] = xml:match('<Text id="engineDecksIconLabel_' .. cap .. "_" .. n .. '"[^>]*>')
            assert.is_truthy(tags[n], cap .. " " .. n)
        end
        return tags
    end

    it("B1. every line of every icon a Decks half can show fits the label box (0.5 em a character)", function()
        local tag = label_tags("Red")[1]
        local w = tonumber(attr(tag, "width"))
        local px = EM * tonumber(attr(tag, "fontSize"))
        local n = 0
        -- AMENDED S394 (four icons, 170 px labels): the agent half's styles are pills, never labels (S384); their
        -- fit is s384 S7's and s394 I3's
        for role, keys in pairs(DecksUI.ROLE_ICONS) do
            for _, key in ipairs(role ~= "agent" and keys or {}) do
                local icon = DecksUI.ICONS[key]
                for _, line in ipairs({ icon.line1, icon.line2, icon.off_line2 or "" }) do
                    n = n + 1
                    assert.is_true(
                        #line * px <= w,
                        role .. "/" .. key .. ": '" .. line .. "' is " .. #line * px .. " px"
                    )
                end
            end
        end
        assert.is_true(n >= 21)
    end)

    it("B2. the label boxes do not overlap one another and stay inside the half; the ring is centred", function()
        for _, cap in ipairs({ "Red", "Blue" }) do
            local tags = label_tags(cap)
            local prev_right = 0
            -- AMENDED S419 (owner, 2026-12-30): ICON_SLOTS counts the Hard half's fifth slot, declared hidden where
            -- that half's narrower five-slot row puts it (spec/s419_deck_style_split_spec.lua A2); the declared deck
            -- row is the first four
            for n = 1, #DecksUI.ROLE_ICONS.human do
                local x = tonumber(attr(tags[n], "offsetXY"):match("^(%-?%d+)"))
                local w = tonumber(attr(tags[n], "width"))
                assert.is_true(x >= prev_right, cap .. " " .. n .. " overlaps its neighbour")
                assert.is_true(x + w <= DecksUI.HALF_W, cap .. " " .. n .. " leaves the half")
                prev_right = x + w
                local ring = DecksUI.get_xml():match('<Panel id="engineDecksIconRing_' .. cap .. "_" .. n .. '"[^>]*>')
                local rx = tonumber(attr(ring, "offsetXY"):match("^(%-?%d+)"))
                local rw = tonumber(attr(ring, "width"))
                assert.are.equal(x + w / 2, rx + rw / 2, cap .. " " .. n .. " ring off the label's centre")
            end
        end
    end)

    -- AMENDED S407 (owner, 2026-12-29): the styles are Base, Strategist (Male Lab), Strategist (Malediction Stats)
    it("B3. the labels' wording", function()
        assert.are.equal("plays from the board", DecksUI.ICONS.style_official.line2)
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("recommended list", DecksUI.ICONS.style_malelab.line2)
        assert.are.equal("Malediction Stats", DecksUI.ICONS.style_mstats.line2)
    end)
end)

-- AMENDED S410 (owner, 2026-12-30): the card shows only while the deck builder's permission is pending, which a probe
-- (DeckBuild.probe, sent when Custom is picked) finds out; so here the probe is held unanswered (the permission
-- pending) unless a test answers it. With the probe known pending a LOAD shows the card at once, and no timeout
-- counts until the address answers. The new behaviour's own cases are spec/s410_permission_notice_spec.lua.
describe("S355 C: a LOAD waiting on TTS's Permissions prompt", function()
    local cbs
    local probes

    before_each(function()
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
    end)

    after_each(function()
        DeckBuild.forget_hosts()
    end)

    local function open_and_load(side, color)
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose(side or "red", "custom")
        record()
        return DecksUI.load_url(side or "red", color or "Red", "https://malediction.gg/deck/1/tts")
    end

    local function card_up()
        return writes["engineDecksWait.active"] == "true" and writes["engineDecksPanel.active"] == "false"
    end

    local function panel_back()
        return writes["engineDecksWait.active"] == "false" and writes["engineDecksPanel.active"] == "true"
    end

    -- AMENDED S410: 260 high (the note says why and what is sent), titled "Permission needed"
    it("C0. the card is declared hidden, with the Decks XML, at about 560 x 260, centred, for everyone", function()
        local xml = DecksUI.get_xml()
        local tag = xml:match('<Panel id="engineDecksWait"[^>]*>')
        assert.is_truthy(tag)
        assert.are.equal("false", attr(tag, "active"))
        assert.are.equal("MiddleCenter", attr(tag, "rectAlignment"))
        assert.are.equal("560", attr(tag, "width"))
        assert.are.equal("260", attr(tag, "height"))
        assert.is_nil(attr(tag, "visibility"))
        -- (not inside the Decks panel: it shows while that panel is hidden)
        local panel_at = xml:find('<Panel id="engineDecksPanel"', 1, true)
        local wait_at = xml:find('<Panel id="engineDecksWait"', 1, true)
        local depth = 0
        for slash, rest in xml:sub(panel_at, wait_at - 1):gmatch("<(/?)Panel([^>]*)>") do
            if slash == "/" then
                depth = depth - 1
            elseif rest:sub(-1) ~= "/" then
                depth = depth + 1
            end
        end
        assert.are.equal(0, depth, "the wait card is declared inside the Decks panel")
        local back = xml:match('<Button id="engineDecksWaitBack"[^>]*>')
        assert.are.equal("Back to decks", attr(back, "text"))
        assert.are.equal("onDecksWaitBack", attr(back, "onClick"))
        assert.are.equal("function", type(_G.onDecksWaitBack))
        local function text_of(id)
            return attr(xml:match('<Text id="' .. id .. '"[^>]*>'), "text")
        end
        assert.are.equal("Permission needed", text_of("engineDecksWaitTitle"))
        -- AMENDED S410 (owner, "Drop the host"): declared with the solo line; the host is named at show time online
        assert.are.equal("Open Permissions (bottom left) and click Allow for This Mod.", text_of("engineDecksWaitLine"))
        assert.are.equal(DecksUI.WAIT_TEXT.note, text_of("engineDecksWaitNote"))
        assert.is_truthy(text_of("engineDecksWaitNote"):find("malediction.gg", 1, true))
    end)

    -- AMENDED S410: 1.5 s (was 3), counted from Custom (the probe); a LOAD while the probe is pending: at once
    it("C1. after D.PERMISSION_HINT_S (1.5 s) with no reply the panel goes and the card shows", function()
        assert.are.equal(1.5, DecksUI.PERMISSION_HINT_S)
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        assert.is_nil(writes["engineDecksWait.active"])
        assert.are.equal(1, _tts_mock.wait_time_pending())
        assert.are.equal(DecksUI.PERMISSION_HINT_S, _tts_mock.wait_time_seconds(1))
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        assert.is_nil(writes["engineDecksWait.visibility"])
        assert.is_nil(writes["engineDecksPanel.visibility"])
        -- Back, then a LOAD while it is still pending: the card at once
        _G.onDecksWaitBack({ color = "Red" })
        record()
        assert.is_true(DecksUI.load_url("red", "Red", "https://malediction.gg/deck/1/tts"))
        assert.is_true(card_up())
    end)

    -- AMENDED S410: the probe's answer before the 1.5 s (the address allowed): no card, for the probe or a LOAD
    it("C1b. a reply before the 1.5 s: the card never shows", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        probes[1].cb({ response_code = 404, text = "" })
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/1/tts")
        _tts_mock.wait_time_step()
        cbs[1](import_from("griza"))
        assert.are_not.equal("true", writes["engineDecksWait.active"])
        assert.are_not.equal("false", writes["engineDecksPanel.active"])
    end)

    it("C2. a reply (used, or refused) hides the card and brings the panel back with its status line", function()
        open_and_load()
        _tts_mock.wait_time_step()
        cbs[1](import_from("griza"))
        assert.is_true(panel_back())
        assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("Custom deck loaded", 1, true))
        -- a refusal too
        record()
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/2/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        cbs[2](nil, "the deck builder did not answer (404)")
        assert.is_true(panel_back())
        assert.is_truthy(writes["engineDecksStatus_Red.text"]:find("404", 1, true))
    end)

    -- AMENDED S410: no timeout counts while the permission is pending (the dead end of a LOAD that had to be
    -- pressed again after Allow); the address's answer takes the card down and starts the 20 s; then it is a failure
    it("C2b. the 20 s timeout counts from the address's answer, and says so (C3: the line fits the status)", function()
        open_and_load()
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        _tts_mock.wait_timeout()
        assert.is_true(card_up())
        assert.are.equal("Reading the deck...", writes["engineDecksStatus_Red.text"])
        probes[1].cb({ response_code = 200, text = "[]" })
        assert.is_true(panel_back())
        _tts_mock.wait_timeout()
        local line = writes["engineDecksStatus_Red.text"]
        assert.are.equal(DecksUI.TIMEOUT_LINE, line)
        assert.is_truthy(line:find("did not answer in 20 s", 1, true))
        assert.is_truthy(line:find("then press LOAD again.", 1, true))
        assert.is_true(#DecksUI.TIMEOUT_LINE <= DecksUI.STATUS_MAX)
    end)

    it("C2c. Back to decks: the card goes and the panel is back at once; the request still answers", function()
        open_and_load()
        _tts_mock.wait_time_step()
        _G.onDecksWaitBack({ color = "Red" })
        assert.is_true(panel_back())
        assert.are.equal("Reading the deck...", writes["engineDecksStatus_Red.text"])
        cbs[1](import_from("griza"))
        assert.are.equal("griza", DecksUI.sides.red.seeker)
    end)

    it("C2d. a superseded LOAD's slow reply changes nothing and leaves the live request's card up", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/1/tts")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/2/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        record()
        cbs[1](import_from("griza"))
        assert.are.equal("sigrith", DecksUI.sides.red.seeker)
        assert.is_nil(writes["engineDecksWait.active"])
        assert.is_nil(writes["engineDecksPanel.active"])
        -- the live reply is used and brings the panel back
        cbs[2](import_from("thundersteps"))
        assert.are.equal("thundersteps", DecksUI.sides.red.seeker)
        assert.is_true(panel_back())
    end)

    -- AMENDED S410: the LOADs' own timers run for an address the probe did not ask about (another site); the probe
    -- (malediction.gg) is answered first, so only the two LOAD timers are left
    it("C2e. stale 1.5 s timers of answered or superseded LOADs never show the card", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        probes[1].cb({ response_code = 200, text = "[]" })
        _tts_mock.wait_time_step()
        DecksUI.load_url("red", "Red", "https://decks.example.org/deck/1.json")
        DecksUI.load_url("red", "Red", "https://decks.example.org/deck/2.json")
        -- the live LOAD is answered before its 3 s; the first one was superseded: both timers are stale
        cbs[2](import_from("griza"))
        cbs[1](import_from("thundersteps"))
        record()
        assert.are.equal(2, _tts_mock.wait_time_pending())
        _tts_mock.wait_time_step()
        assert.is_nil(writes["engineDecksWait.active"])
        assert.is_nil(writes["engineDecksPanel.active"])
        assert.are.equal("griza", DecksUI.sides.red.seeker)
    end)

    it("C2f. the card is the latest waiting LOAD's: another half's reply does not take it down", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        DecksUI.choose("red", "custom")
        DecksUI.choose("blue", "custom")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/1/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        _G.onDecksWaitBack({ color = "Blue" })
        DecksUI.load_url("blue", "Blue", "https://malediction.gg/deck/2/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        -- Red's (still current) reply is used, but the card stays: Blue's request still waits
        record()
        cbs[1](import_from("griza"))
        assert.are.equal("griza", DecksUI.sides.red.seeker)
        assert.is_nil(writes["engineDecksWait.active"])
        assert.is_nil(writes["engineDecksPanel.active"])
        cbs[2](import_from("griza"))
        assert.is_true(panel_back())
    end)

    it("C4. the card never stays up: Ready for both, close, reset, a reopen, a new LOAD", function()
        -- Ready for both (the loading stage)
        open_and_load()
        _tts_mock.wait_time_step()
        cbs[1](nil, "x")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/2/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        DecksUI.choose("red", "official")
        onConfirmDecks()
        assert.are.equal("loading", DecksUI.stage)
        assert.are.equal("false", writes["engineDecksWait.active"])
        assert.are.equal("true", writes["engineDecksPanel.active"])
        -- close / reset
        for _, take_down in ipairs({ DecksUI.close, DecksUI.reset }) do
            open_and_load()
            _tts_mock.wait_time_step()
            assert.is_true(card_up())
            take_down()
            assert.are.equal("false", writes["engineDecksWait.active"])
            assert.are.equal("false", writes["engineDecksPanel.active"])
            -- its timeout afterwards brings nothing back
            record()
            _tts_mock.wait_timeout()
            assert.is_nil(writes["engineDecksWait.active"])
            assert.is_nil(writes["engineDecksPanel.active"])
        end
        -- a reopen (a new game's Decks screen)
        open_and_load()
        _tts_mock.wait_time_step()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("false", writes["engineDecksWait.active"])
        assert.are.equal("true", writes["engineDecksPanel.active"])
        -- a new LOAD
        DecksUI.choose("red", "custom")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/3/tts")
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        record()
        -- AMENDED S410: a new LOAD while the permission is still pending takes the card over (it stays up); once the
        -- address has answered, a new LOAD takes a card still up down (as before)
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/4/tts")
        assert.is_true(card_up())
        assert.is_true(DecksUI._wait_for == DecksUI._load.red)
        -- (a card still up for another address, which the deck builder's answer leaves alone)
        DecksUI._show_wait({ host = "decks.example.org" })
        probes[1].cb({ response_code = 200, text = "[]" })
        assert.is_true(card_up())
        record()
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/5/tts")
        assert.are.equal("false", writes["engineDecksWait.active"])
        assert.are.equal("true", writes["engineDecksPanel.active"])
    end)

    it("C4b. a reload: the card is declared hidden and the Decks state forgets it", function()
        open_and_load()
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        DecksUI.reset()
        assert.is_nil(DecksUI._wait_for)
        assert.is_truthy(DecksUI.get_xml():find('<Panel id="engineDecksWait" active="false"', 1, true))
    end)

    it("C5. while the card is up the enlarged card is hidden and a hover shows none", function()
        DecksUI.open({ red = "sigrith", blue = "thundersteps" })
        _G.onDecksCardHover_Blue({ color = "Blue" }, nil, "engineDecksCard_Blue_1")
        -- AMENDED S386 (owner, second review): a hover only lifts the card; the full-size card comes on a click
        _G.onDecksCardClick_Blue({ color = "Blue" }, "-1", "engineDecksCard_Blue_1")
        assert.are.equal("true", writes["engineDecksBig_All.active"])
        DecksUI.choose("red", "custom")
        DecksUI.load_url("red", "Red", "https://malediction.gg/deck/1/tts")
        _tts_mock.wait_time_step()
        assert.are.equal("false", writes["engineDecksBig_All.active"])
        assert.is_false(DecksUI.hover("blue", "engineDecksCard_Blue_1", true, "Blue"))
        assert.are.equal("false", writes["engineDecksBig_All.active"])
    end)

    it("C6. Back to decks: online a seated colour may press it, a spectator may not", function()
        State.hot_seat = false
        open_and_load()
        _tts_mock.wait_time_step()
        assert.is_true(card_up())
        record()
        _G.onDecksWaitBack({ color = "White" })
        assert.is_nil(writes["engineDecksWait.active"])
        assert.is_false(DecksUI.wait_back("Grey"))
        -- the other seat may (the card is the same for everyone)
        assert.is_true(DecksUI.wait_back("Blue"))
        assert.is_true(panel_back())
        -- nothing to go back from
        assert.is_false(DecksUI.wait_back("Red"))
    end)
end)
