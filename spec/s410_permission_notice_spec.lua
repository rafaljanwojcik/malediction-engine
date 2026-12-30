-- S410 (owner, 2026-12-30): "do we somehow notify user they have a permission to grant and why its requested? It
-- should be transparent" and "Can't we automatically detect its pending and make the UI smaller and ask them to
-- approve it (and give reason why its asked)? Like it is when loading custom deck".
--
-- Tabletop Simulator 2.0 holds a mod's first request to each address until the host clicks "Allow for This Mod" in
-- the game's Permissions panel (bottom left, drawn UNDER the mod's XmlUI); the request's callback does not run
-- meanwhile. The mod cannot read the permission, only see that a request has not answered. So:
--   P (connector, 127.0.0.1): the pairing panel's own /pair_request is the probe. No answer after
--     AgentLink.PERMISSION_HINT_S (1.5 s): the wait card with the reason; any answer (in any link generation) takes it
--     down and the panel is back; a Pair pressed meanwhile goes on by itself; its timeout counts only from the first
--     answer. An address that has answered is not asked about again this load.
--   D (Decks screen) and A (Deck Workshop), malediction.gg: a link import opened sends one GET to
--     DeckBuild.PROBE_URL (once per load); no answer after PERMISSION_HINT_S: the wait card; the answer takes it down.
--     A LOAD while the permission is pending shows the card, never times out meanwhile, and loads by itself once the
--     address answers (its timeout starts then).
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
require("lua.data.workshop_data")
require("lua.deck_build")
require("lua.workshop_build")
require("lua.workshop_analysis")
require("lua.workshop_counter")
require("lua.workshop_play")
require("lua.loading")
require("lua.decks_ui")
require("lua.analyser_ui")
require("lua.agent_view")
require("lua.agent_link")

local AL = AgentLink
local A = AnalyserUI
local D = DecksUI
local saved = {}
local attrs
local web

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

---Every request is kept until a test answers it: the connector's POSTs and the GETs (the probe, a LOAD).
local function install_web()
    web = { reqs = {}, gets = {} }
    _G.WebRequest = {
        custom = function(url, _, _, _, _, cb)
            table.insert(web.reqs, {
                url = url,
                cb = cb,
                route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$"),
            })
            return {}
        end,
        get = function(url, cb)
            table.insert(web.gets, { url = url, cb = cb })
            return {}
        end,
    }
end

local function last(route)
    for i = #web.reqs, 1, -1 do
        local r = web.reqs[i]
        if not r.done and r.route == route then
            return r
        end
    end
    return nil
end

local function reply(r, code, body)
    assert(r, "no such request")
    r.done = true
    r.cb({
        is_done = true,
        is_error = code == 0 or code >= 400,
        response_code = code,
        text = type(body) == "table" and AgentView.json(body) or (body or ""),
    })
end

local function gets_to(url)
    local out = {}
    for _, g in ipairs(web.gets) do
        if g.url == url then
            out[#out + 1] = g
        end
    end
    return out
end

local function answer_get(g, code, text)
    assert(g, "no such GET")
    g.done = true
    g.cb({ is_error = code >= 400, response_code = code, text = text or "" })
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
    install_web()
    AL.reset()
    AL._parked = {}
    DeckBuild.forget_hosts()
    D.reset()
    UI_Engine.landing_open = true
    A.close(true)
    A.sides = {}
    _tts_mock.wait_reset()
    _tts_mock.wait_time_defer(true)
    stub(_G, "printToAll", function() end)
    attrs = {}
    stub(_G.UI, "setAttribute", function(id, a, value)
        attrs[id .. "." .. a] = value
    end)
end)

after_each(function()
    AL.reset()
    AL._parked = {}
    D.reset()
    A.close(true)
    A.sides = {}
    DeckBuild.forget_hosts()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _tts_mock.wait_reset()
    _tts_mock.restore()
end)

local function live(name)
    for _, c in ipairs(AL.chains) do
        if c.live and c.name == name then
            return true
        end
    end
    return false
end

local function pair_card_up()
    return attrs["enginePairWait.active"] == "true" and attrs["engineAgentPanel.active"] == "false"
end

local function pair_panel_back()
    return attrs["enginePairWait.active"] == "false" and attrs["engineAgentPanel.active"] == "true"
end

describe("S410 P: the connector (127.0.0.1)", function()
    it(
        "P1. the panel's /pair_request is the probe: 1.5 s without an answer shows the card; the answer, back",
        function()
            assert.are.equal(1.5, AL.PERMISSION_HINT_S)
            AL.open_panel("start", "Red")
            assert.are.equal(1, #web.reqs, "the panel sends one request: its own /pair_request")
            assert.is_truthy(last("/pair_request"))
            assert.is_true(live("permission_hint"))
            assert.is_false(live("pair_timeout"), "no timeout while the permission may be pending")
            assert.is_true(AL._permission_hint_check(AL._watch_id))
            assert.is_true(pair_card_up())
            reply(last("/pair_request"), 200, { ok = true })
            assert.is_true(pair_panel_back())
            assert.is_true(AL.host_ok)
        end
    )

    it("P2. an address that answered (any answer: status 0 too) is not asked about again this load", function()
        AL.open_panel("start", "Red")
        reply(last("/pair_request"), 0, "")
        assert.is_true(AL.host_ok)
        AL.cancel()
        attrs = {}
        AL.open_panel("start", "Red")
        assert.is_false(live("permission_hint"))
        assert.is_true(live("pair_timeout"), "an allowed address: the timeout counts at once")
        assert.is_false(AL._permission_hint_check(AL._watch_id))
        assert.is_nil(attrs["enginePairWait.active"])
        -- its timeout is then a real failure: the line does not send the player to Permissions
        assert.is_true(AL._pair_timeout_check(AL._watch_id))
        assert.are.equal(AL.PAIR_TIMEOUT_LINE, attrs["engineAgentPanelText.text"])
        assert.is_nil(AL.PAIR_TIMEOUT_LINE:find("Permissions", 1, true))
        -- a new load forgets it
        AL.reset()
        assert.is_false(AL.host_ok)
    end)

    it("P3. Pair pressed while pending: no timeout counts; the first answer brings the panel back; it pairs", function()
        local paired = 0
        stub(AL, "_on_paired", function()
            paired = paired + 1
        end)
        AL.open_panel("start", "Red")
        local probe = last("/pair_request")
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        local id = AL._watch_id
        assert.is_true(AL._permission_hint_check(id))
        assert.is_true(pair_card_up())
        -- the wait is no failure while the permission is pending
        assert.is_false(live("pair_timeout"))
        assert.is_false(AL._pair_timeout_check(id))
        assert.are.equal("pairing", AL.state)
        -- Allow clicked: the held probe answers first (its link generation was dropped by the Pair)
        reply(probe, 200, { ok = true })
        assert.is_true(pair_panel_back())
        assert.are.equal("pairing...", attrs["engineAgentPanelReason.text"])
        assert.is_true(live("pair_timeout"), "the timeout starts at the first answer")
        -- the held Pair answers: paired without a second press
        reply(last("/pair"), 200, { ok = true, token = "tok_S410_0123456789abcdef", protocol = 2 })
        assert.are.equal(1, paired)
        assert.are.equal("paired", AL.state)
        assert.is_false(live("pair_timeout"))
    end)

    it("P4. the card's words: what is asked, why, what goes where; online the host is named", function()
        local xml = AL.wait_xml()
        local function text_of(part)
            return attr(xml:match('<Text id="enginePairWait' .. part .. '"[^>]*>'), "text")
        end
        assert.are.equal("Permission needed", text_of("Title"))
        assert.are.equal("Open Permissions (bottom left) and click Allow for This Mod.", text_of("Line"))
        local note = text_of("Note")
        assert.is_truthy(note:find("asks before a mod first connects to an address", 1, true))
        assert.is_truthy(note:find("connector on this computer (127.0.0.1) only", 1, true))
        assert.is_truthy(note:find("the pairing code", 1, true))
        assert.is_truthy(note:find("as the agent's seat sees it", 1, true))
        assert.is_nil(xml:find("[\128-\255]"))
        -- online the card is everyone's; the prompt is on the host's screen
        State.hot_seat = false
        AL.open_panel("start", "Red")
        AL._permission_hint_check(AL._watch_id)
        assert.are.equal(
            "The host: open Permissions (bottom left) and click Allow for This Mod.",
            attrs["enginePairWaitLine.text"]
        )
    end)

    it("P5. the pairing panel has an always-visible permission line (not inside the help)", function()
        local xml = UI_Engine.get_xml()
        local panel = xml:match('<Panel id="engineAgentPanel".-</Panel>')
        assert.is_truthy(panel)
        local line = panel:match('<Text id="engineAgentPanelPermission"[^>]*>')
        assert.is_truthy(line)
        local text = attr(line, "text")
        assert.is_truthy(text:find("may ask you to allow this connection (Permissions, bottom left)", 1, true))
        assert.is_truthy(text:find("only to the connector on this computer", 1, true))
        local help_at = panel:find('id="engineAgentHelp"', 1, true)
        assert.is_true(panel:find('id="engineAgentPanelPermission"', 1, true) < help_at)
        -- the help keeps its Permissions step
        assert.is_truthy(panel:find("1. Allow the connection: open Permissions (bottom left)", 1, true))
        -- the panel grew by the line
        assert.are.equal("340", attr(panel:match("<Panel[^>]*>"), "height"))
        assert.are.equal(340, AL.PANEL_HEIGHT.closed)
        assert.are.equal(645, AL.PANEL_HEIGHT.help)
    end)

    it("P6. Cancel while pending leaves nothing running: no card, no hint, no timeout", function()
        AL.open_panel("start", "Red")
        AL._permission_hint_check(AL._watch_id)
        AL.cancel()
        assert.are.equal("false", attrs["enginePairWait.active"])
        assert.is_false(live("permission_hint"))
        assert.is_false(live("pair_timeout"))
        -- the probe's late answer opens nothing
        attrs = {}
        reply(last("/pair_request"), 200, { ok = true })
        assert.is_nil(attrs["enginePairWait.active"])
        assert.is_nil(attrs["engineAgentPanel.active"])
    end)
end)

local function deck_card_up()
    return attrs["engineDecksWait.active"] == "true" and attrs["engineDecksPanel.active"] == "false"
end

local function deck_panel_back()
    return attrs["engineDecksWait.active"] == "false" and attrs["engineDecksPanel.active"] == "true"
end

describe("S410 D: the Decks screen (malediction.gg)", function()
    local function open_custom(side)
        D.open({ red = "sigrith", blue = "thundersteps" })
        return D.choose(side or "red", "custom")
    end

    it("D1. Custom on a human half sends one probe that carries nothing of the player's; never a second", function()
        assert.are.equal("https://malediction.gg/wp-json/malediction/v1/deck", DeckBuild.PROBE_URL)
        assert.are.equal("malediction.gg", DeckBuild.host_of(DeckBuild.PROBE_URL))
        assert.is_true(open_custom("red"))
        assert.are.equal(1, #gets_to(DeckBuild.PROBE_URL))
        D.choose("blue", "custom")
        D.choose("red", "official")
        D.choose("red", "custom")
        assert.are.equal(1, #gets_to(DeckBuild.PROBE_URL), "one probe per load")
        assert.are.equal(1, #web.gets)
        -- answered: still none
        answer_get(web.gets[1], 404, "{}")
        D.open({ red = "sigrith", blue = "thundersteps" })
        D.choose("red", "custom")
        assert.are.equal(1, #web.gets)
    end)

    it("D2. no answer after 1.5 s: the card with the reason; the answer takes it down", function()
        assert.are.equal(1.5, D.PERMISSION_HINT_S)
        open_custom()
        assert.are.equal(1, _tts_mock.wait_time_pending())
        assert.are.equal(1.5, _tts_mock.wait_time_seconds(1))
        _tts_mock.wait_time_step()
        assert.is_true(deck_card_up())
        assert.are.equal(D.WAIT_TEXT.note, attrs["engineDecksWaitNote.text"])
        answer_get(gets_to(DeckBuild.PROBE_URL)[1], 200, "[]")
        assert.is_true(deck_panel_back())
    end)

    it("D3. an answer within 1.5 s (an error counts): the card never shows", function()
        open_custom()
        answer_get(gets_to(DeckBuild.PROBE_URL)[1], 500, "")
        _tts_mock.wait_time_step()
        assert.is_nil(attrs["engineDecksWait.active"])
        assert.is_true(DeckBuild.host_answered("malediction.gg"))
    end)

    it(
        "D4. LOAD while pending: the card at once, no timeout meanwhile; Allow: it loads with no second press",
        function()
            local cbs = {}
            stub(DeckBuild, "fetch_import", function(_, f)
                cbs[#cbs + 1] = f
                return true
            end)
            open_custom()
            assert.is_true(D.load_url("red", "Red", "https://malediction.gg/wp-json/malediction/v1/deck/7/tts"))
            assert.is_true(deck_card_up())
            -- 20 s go by: the wait is no failure while the permission is pending
            assert.are.equal(0, _tts_mock.wait_pending())
            _tts_mock.wait_timeout()
            assert.are.equal("Reading the deck...", attrs["engineDecksStatus_Red.text"])
            assert.is_truthy(D._load.red)
            -- Allow: the probe answers; the card goes and the timeout starts now
            answer_get(gets_to(DeckBuild.PROBE_URL)[1], 200, "[]")
            assert.is_true(deck_panel_back())
            assert.are.equal(1, _tts_mock.wait_pending())
            -- the held LOAD answers: the deck is used
            cbs[1](import_of("griza"))
            assert.are.equal("griza", D.sides.red.seeker)
            assert.is_truthy(attrs["engineDecksStatus_Red.text"]:find("Custom deck loaded", 1, true))
        end
    )

    it("D5. LOAD to an address that has answered: no card; no reply in 20 s is a real failure", function()
        local cbs = {}
        stub(DeckBuild, "fetch_import", function(_, f)
            cbs[#cbs + 1] = f
            return true
        end)
        open_custom()
        answer_get(gets_to(DeckBuild.PROBE_URL)[1], 200, "[]")
        D.load_url("red", "Red", "https://malediction.gg/wp-json/malediction/v1/deck/7/tts")
        _tts_mock.wait_time_step()
        assert.are_not.equal("true", attrs["engineDecksWait.active"])
        _tts_mock.wait_timeout()
        assert.are.equal(D.TIMEOUT_LINE, attrs["engineDecksStatus_Red.text"])
        assert.is_truthy(D.TIMEOUT_LINE:find("press LOAD again", 1, true))
        assert.is_nil(D.TIMEOUT_LINE:find("Permissions", 1, true))
        assert.is_true(#D.TIMEOUT_LINE <= D.STATUS_MAX)
    end)

    it(
        "D6. Back to decks puts the probe card away for this screen; a LOAD still shows its card; a reopen too",
        function()
            stub(DeckBuild, "fetch_import", function()
                return true
            end)
            open_custom("red")
            _tts_mock.wait_time_step()
            assert.is_true(deck_card_up())
            _G.onDecksWaitBack({ color = "Red" })
            assert.is_true(deck_panel_back())
            attrs = {}
            D.choose("blue", "custom")
            _tts_mock.wait_time_step()
            assert.is_nil(attrs["engineDecksWait.active"])
            D.load_url("red", "Red", "https://malediction.gg/wp-json/malediction/v1/deck/7/tts")
            assert.is_true(deck_card_up())
            _G.onDecksWaitBack({ color = "Red" })
            -- a new screen: the probe card again
            open_custom("red")
            _tts_mock.wait_time_step()
            assert.is_true(deck_card_up())
        end
    )

    it("D7. a probe timer of a closed or reset screen does nothing", function()
        for _, take_down in ipairs({ D.close, D.reset }) do
            open_custom()
            take_down()
            attrs = {}
            _tts_mock.wait_time_step()
            assert.is_nil(attrs["engineDecksWait.active"])
            assert.is_nil(attrs["engineDecksPanel.active"])
        end
    end)

    it("D8. the real LOAD's own answer proves the address too (the probe still out): the card goes", function()
        open_custom()
        D.load_url("red", "Red", "https://malediction.gg/wp-json/malediction/v1/deck/7/tts")
        assert.is_true(deck_card_up())
        local load = nil
        for _, g in ipairs(web.gets) do
            if g.url ~= DeckBuild.PROBE_URL then
                load = g
            end
        end
        assert.is_truthy(load)
        answer_get(load, 404, "")
        assert.is_true(deck_panel_back())
        assert.is_true(DeckBuild.host_answered("malediction.gg"))
        assert.is_truthy(attrs["engineDecksStatus_Red.text"]:find("404", 1, true))
    end)

    it("D9. a link to another address: the card names that address, and its own answer clears it", function()
        local cbs = {}
        stub(DeckBuild, "fetch_import", function(_, f)
            cbs[#cbs + 1] = f
            return true
        end)
        open_custom()
        answer_get(gets_to(DeckBuild.PROBE_URL)[1], 200, "[]")
        D.load_url("red", "Red", "https://decks.example.org/deck/7.json")
        _tts_mock.wait_time_step()
        assert.is_true(deck_card_up())
        local note = attrs["engineDecksWaitNote.text"]
        assert.is_truthy(note:find("goes to decks.example.org (the address in the link you pasted) only", 1, true))
        -- no timeout while that address has not answered
        _tts_mock.wait_timeout()
        assert.is_truthy(D._load.red)
        DeckBuild.mark_answered("decks.example.org")
        assert.is_true(deck_panel_back())
        assert.are.equal(1, _tts_mock.wait_pending())
    end)

    it("D10. the card's words (declared with the solo line) and its size", function()
        local xml = D.get_xml()
        local tag = xml:match('<Panel id="engineDecksWait"[^>]*>')
        assert.are.equal("560", attr(tag, "width"))
        assert.are.equal("260", attr(tag, "height"))
        local function text_of(part)
            return attr(xml:match('<Text id="engineDecksWait' .. part .. '"[^>]*>'), "text")
        end
        assert.are.equal("Permission needed", text_of("Title"))
        -- (owner, "Drop the host": the declared line is the solo one; H below)
        assert.are.equal("Open Permissions (bottom left) and click Allow for This Mod.", text_of("Line"))
        local note = text_of("Note")
        assert.is_truthy(note:find("malediction.gg (the official deck builder) only", 1, true))
        assert.is_truthy(note:find("one check that sends nothing", 1, true))
        assert.is_truthy(note:find("the deck link you paste", 1, true))
        -- the note fits its box: 520 px at 13 px (0.5 em a character), 1.3 lines of height a line
        local ntag = xml:match('<Text id="engineDecksWaitNote"[^>]*>')
        local w, h, size =
            tonumber(attr(ntag, "width")), tonumber(attr(ntag, "height")), tonumber(attr(ntag, "fontSize"))
        for _, n in ipairs({ note, AL.WAIT_NOTE, D.wait_note("decks.example.org") }) do
            local lines = math.ceil(#n * 0.5 * size / w)
            assert.is_true(lines * 1.3 * size <= h, lines .. " lines: " .. n)
        end
    end)
end)

local function an_card_up()
    return attrs["engineAnalyserWait.active"] == "true" and attrs["engineAnalyserPanel.active"] == "false"
end

local function an_panel_back()
    return attrs["engineAnalyserWait.active"] == "false" and attrs["engineAnalyserPanel.active"] == "true"
end

describe("S410 A: the Deck Workshop (malediction.gg)", function()
    it("A1. it opens on the link import: one probe; pending after 1.5 s: the card; the answer: back", function()
        A.open("Red")
        assert.are.equal(1, #gets_to(DeckBuild.PROBE_URL))
        _tts_mock.wait_time_step()
        assert.is_true(an_card_up())
        assert.are.equal(D.WAIT_TEXT.title, attr(A.get_xml():match('<Text id="engineAnalyserWaitTitle"[^>]*>'), "text"))
        answer_get(gets_to(DeckBuild.PROBE_URL)[1], 200, "[]")
        assert.is_true(an_panel_back())
        -- a reopen: no second probe
        A.close(true)
        A.open("Red")
        assert.are.equal(1, #gets_to(DeckBuild.PROBE_URL))
    end)

    it("A2. LOAD while pending: the card at once, no timeout meanwhile; Allow: it loads by itself", function()
        local cbs = {}
        stub(DeckBuild, "fetch_import", function(_, f)
            cbs[#cbs + 1] = f
            return true
        end)
        A.open("Red")
        assert.is_true(A.load_url("Red", "https://malediction.gg/wp-json/malediction/v1/deck/7/tts"))
        assert.is_true(an_card_up())
        _tts_mock.wait_timeout()
        assert.is_truthy(A._load)
        answer_get(gets_to(DeckBuild.PROBE_URL)[1], 200, "[]")
        assert.is_true(an_panel_back())
        assert.are.equal(1, _tts_mock.wait_pending())
        cbs[1](import_of("griza"))
        assert.are.equal("griza", A.sides.mine.seeker)
    end)

    it("A3. Back to workshop: the probe card stays away (the link view again too) until the next open", function()
        A.open("Red")
        _tts_mock.wait_time_step()
        assert.is_true(an_card_up())
        _G.onAnalyserWaitBack({ color = "Red" })
        assert.is_true(an_panel_back())
        attrs = {}
        A.set_mode("build", "Red")
        A.set_mode("link", "Red")
        _tts_mock.wait_time_step()
        assert.is_nil(attrs["engineAnalyserWait.active"])
        A.close(true)
        A.open("Red")
        _tts_mock.wait_time_step()
        assert.is_true(an_card_up())
        -- closed while the timer waits: nothing
        A.close(true)
        A.open("Red")
        A.close(true)
        attrs = {}
        _tts_mock.wait_time_step()
        assert.is_nil(attrs["engineAnalyserWait.active"])
    end)
end)

describe("S410 H (owner, 'Drop the host'): the line names the host only when others are connected", function()
    local SOLO = "Open Permissions (bottom left) and click Allow for This Mod."
    local ONLINE = "The host: open Permissions (bottom left) and click Allow for This Mod."

    local function connected(n)
        local list = {}
        for i = 1, n do
            list[i] = { color = (i == 1) and "Red" or "Blue" }
        end
        stub(_G.Player, "getPlayers", function()
            return list
        end)
    end

    it("H1. one shared rule: solo (one player, hot seat), online (two connected, or a table found online)", function()
        connected(1)
        assert.are.equal(SOLO, D.wait_line())
        connected(2)
        assert.are.equal(ONLINE, D.wait_line())
        connected(1)
        State.hot_seat = false
        assert.are.equal(ONLINE, D.wait_line())
        -- a Player that throws reads as solo
        State.hot_seat = true
        stub(_G.Player, "getPlayers", function()
            error("no players")
        end)
        assert.are.equal(SOLO, D.wait_line())
    end)

    for _, n in ipairs({ 1, 2 }) do
        local want = (n == 1) and SOLO or ONLINE
        it(
            "H2. the Decks card, " .. n .. " connected: '" .. want:sub(1, 9) .. "...', for the probe and a LOAD",
            function()
                connected(n)
                stub(DeckBuild, "fetch_import", function()
                    return true
                end)
                D.open({ red = "sigrith", blue = "thundersteps" })
                D.choose("red", "custom")
                _tts_mock.wait_time_step()
                assert.is_true(deck_card_up())
                assert.are.equal(want, attrs["engineDecksWaitLine.text"])
                _G.onDecksWaitBack(nil)
                attrs = {}
                D.load_url("red", "Red", "https://malediction.gg/wp-json/malediction/v1/deck/7/tts")
                assert.is_true(deck_card_up())
                assert.are.equal(want, attrs["engineDecksWaitLine.text"])
            end
        )

        it("H3. the Workshop card, " .. n .. " connected: '" .. want:sub(1, 9) .. "...'", function()
            connected(n)
            A.open("Red")
            _tts_mock.wait_time_step()
            assert.is_true(an_card_up())
            assert.are.equal(want, attrs["engineAnalyserWaitLine.text"])
        end)

        it("H4. the connector card, " .. n .. " connected: '" .. want:sub(1, 9) .. "...'", function()
            connected(n)
            AL.open_panel("start", "Red")
            assert.is_true(AL._permission_hint_check(AL._watch_id))
            assert.are.equal(want, attrs["enginePairWaitLine.text"])
        end)
    end
end)
