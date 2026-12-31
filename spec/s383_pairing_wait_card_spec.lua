-- S383 (owner's review of the Decks screen recordings, item 4): a pairing request Tabletop Simulator 2.0 holds for
-- its Permissions prompt. The block itself cannot be seen, only that the request got no answer: after
-- AgentLink.PERMISSION_HINT_S (3 s) without one, the pairing panel steps aside for the deck import's style of wait
-- card (DecksUI.wait_card_xml, the builder the Decks screen and the Deck Analyser use) with the Permissions
-- instruction and a way back; after AgentLink.PAIR_TIMEOUT_S the card goes and the panel says the request had no
-- answer. The answer takes the card down; an older request's late answer never touches a newer request's card.
-- The panel's own hint line (S247, s156 N) is kept as it was.
require("config")
require("cards")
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
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")
require("agent_view")
require("agent_link")
require("decks_ui")

local AL = AgentLink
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

local function install_web()
    web = { reqs = {} }
    _G.WebRequest = {
        custom = function(url, _, _, _, _, cb)
            table.insert(web.reqs, {
                url = url,
                cb = cb,
                route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$"),
            })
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

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Bot._levels = {}
    Bot.vs_bot = false
    State.bot_players = {}
    State.remote_players = {}
    install_web()
    AL.reset()
    AL._parked = {}
    stub(_G, "printToAll", function() end)
    attrs = {}
    stub(_G.UI, "setAttribute", function(id, a, value)
        attrs[id .. "." .. a] = value
    end)
end)

after_each(function()
    AL.reset()
    AL._parked = {}
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    State.bot_players = {}
    State.remote_players = {}
    _tts_mock.restore()
end)

local function card_up()
    return attrs["enginePairWait.active"] == "true" and attrs["engineAgentPanel.active"] == "false"
end

local function panel_back()
    return attrs["enginePairWait.active"] == "false" and attrs["engineAgentPanel.active"] == "true"
end

describe("S383 W: the pairing panel's wait card", function()
    it("W0. the card: the Decks wait card's shape from its builder, the Permissions line, Back to pairing", function()
        local xml = AL.wait_xml()
        local tag = xml:match('<Panel id="enginePairWait"[^>]*>')
        assert.is_truthy(tag)
        assert.are.equal("false", attr(tag, "active"))
        -- the same card as the deck import's (DecksUI.wait_card_xml): size, place, look
        local dtag = DecksUI.get_xml():match('<Panel id="engineDecksWait"[^>]*>')
        assert.are.equal((dtag:gsub("engineDecksWait", "enginePairWait")), tag)
        assert.are.equal(
            "Open Permissions (bottom left) and click Allow for This Mod.",
            attr(xml:match('<Text id="enginePairWaitLine"[^>]*>'), "text")
        )
        -- AMENDED S410: titled "Permission needed"; the note says the connection goes to the connector only
        assert.are.equal("Permission needed", attr(xml:match('<Text id="enginePairWaitTitle"[^>]*>'), "text"))
        assert.is_truthy(attr(xml:match('<Text id="enginePairWaitNote"[^>]*>'), "text"):find("connector", 1, true))
        local back = xml:match('<Button id="enginePairWaitBack"[^>]*>')
        assert.are.equal("Back to pairing", attr(back, "text"))
        assert.are.equal("onPairWaitBack", attr(back, "onClick"))
        assert.are.equal("function", type(_G.onPairWaitBack))
        assert.is_nil(xml:find("[\128-\255]"))
        assert.is_nil(xml:find("--", 1, true))
    end)

    it("W0b. it is installed with the Decks XML (main.lua installs that), outside the Decks panel, once", function()
        local xml = DecksUI.get_xml()
        local at = xml:find('<Panel id="enginePairWait"', 1, true)
        assert.is_truthy(at)
        assert.is_nil(xml:find('<Panel id="enginePairWait"', at + 1, true))
        local depth = 0
        for slash, rest in xml:sub(1, at - 1):gmatch("<(/?)Panel([^>]*)>") do
            if slash == "/" then
                depth = depth - 1
            elseif rest:sub(-1) ~= "/" then
                depth = depth + 1
            end
        end
        assert.are.equal(0, depth)
    end)

    -- AMENDED S410: 1.5 s (was 3)
    it("W1. the code request with no answer after 1.5 s: the card shows; the answer takes it down", function()
        assert.are.equal(1.5, AL.PERMISSION_HINT_S)
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal("Hard: Claude plays Blue", attrs["engineAgentPanelTitle.text"])
        assert.is_nil(attrs["enginePairWait.active"])
        local id = AL._watch_id
        assert.is_true(AL._permission_hint_check(id))
        assert.is_true(card_up())
        -- the panel's own hint line is still written (s156 N1)
        assert.are.equal(AL.PERMISSION_HINT, attrs["engineAgentPanelReason.text"])
        reply(last("/pair_request"), 200, { ok = true })
        assert.is_true(panel_back())
    end)

    it("W2. an answered request never shows it", function()
        _G.setupVsAgent({ color = "Red" })
        local id = AL._watch_id
        reply(last("/pair_request"), 0, "")
        AL._permission_hint_check(id)
        assert.is_nil(attrs["enginePairWait.active"])
    end)

    it(
        "W3. Back to pairing: the panel is back at once, the request keeps waiting; its answer changes no card",
        function()
            _G.setupVsAgent({ color = "Red" })
            AL._permission_hint_check(AL._watch_id)
            assert.is_true(card_up())
            _G.onPairWaitBack({ color = "Red" })
            assert.is_true(panel_back())
            assert.is_false(AL.pair_wait_back(nil))
            attrs = {}
            reply(last("/pair_request"), 200, { ok = true })
            assert.is_nil(attrs["enginePairWait.active"])
            assert.are.equal("", attrs["engineAgentPanelReason.text"] or "")
        end
    )

    -- AMENDED S410: any answer from the connector's address proves the permission given, so an older request's
    -- late answer takes a newer request's card down too (was: left it up); the newer one still answers by itself
    it("W4. an older request's late answer takes a newer request's card down (the permission is given)", function()
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        AL._permission_hint_check(AL._watch_id)
        assert.is_true(card_up())
        reply(last("/pair_request"), 200, { ok = true })
        assert.is_true(panel_back())
        assert.are.equal("pairing...", attrs["engineAgentPanelReason.text"])
        reply(last("/pair"), 403, { tries_left = 4 })
        assert.truthy(attrs["engineAgentPanelReason.text"]:find("wrong code", 1, true))
    end)

    -- AMENDED S410: while the permission is pending the wait is no failure (the timeout does not count); once the
    -- address has answered, a request with no answer by PAIR_TIMEOUT_S is one, and the line says so (no card then)
    it(
        "W5. no answer by PAIR_TIMEOUT_S once the address answered: the panel says so; pending, older: nothing",
        function()
            assert.are.equal(DecksUI.FETCH_TIMEOUT_S, AL.PAIR_TIMEOUT_S)
            _G.setupVsAgent({ color = "Red" })
            local id = AL._watch_id
            AL._permission_hint_check(id)
            assert.is_true(card_up())
            assert.is_false(AL._pair_timeout_check(id))
            assert.is_true(card_up())
            reply(last("/pair_request"), 200, { ok = true })
            assert.is_true(panel_back())
            -- a Pair to the allowed address that gets no answer
            _G.onAgentCodeChanged(nil, "654321")
            _G.onAgentPair(nil)
            local pid = AL._watch_id
            assert.is_false(AL._permission_hint_check(pid))
            assert.is_true(AL._pair_timeout_check(pid))
            -- AMENDED (second review, C): the line is the panel's top line, seen with the help open or closed
            assert.are.equal(AL.PAIR_TIMEOUT_LINE, attrs["engineAgentPanelText.text"])
            -- the line fits the panel's one reason line (520 px, 15 px text: about 7 px a character)
            assert.is_true(#AL.PAIR_TIMEOUT_LINE * 7 <= 490, AL.PAIR_TIMEOUT_LINE)
            -- AMENDED (second review, C): Pair may be pressed again; the held answer may still pair (R2 below)
            assert.are.equal("unpaired", AL.state)
            -- an older request's timer does not speak for a newer one
            _G.onAgentPair(nil)
            assert.is_false(AL._pair_timeout_check(pid))
            -- the newer one's answer puts the usual line back
            reply(last("/pair"), 403, { tries_left = 4 })
            assert.are.equal(AL.PANEL_LINE, attrs["engineAgentPanelText.text"])
        end
    )

    it("W6. Cancel, and a successful pairing, take the card down", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        AL._permission_hint_check(AL._watch_id)
        _G.onAgentCancel(nil)
        assert.are.equal("false", attrs["enginePairWait.active"])
        assert.are.equal("false", attrs["engineAgentPanel.active"])
        -- paired while the card was up (AMENDED S410: the code request left unanswered, the permission pending)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        AL._permission_hint_check(AL._watch_id)
        assert.is_true(card_up())
        reply(last("/pair"), 200, { ok = true, token = "tok_S383_0123456789abcdef", protocol = 1 })
        assert.are.equal("false", attrs["enginePairWait.active"])
        assert.are.equal("false", attrs["engineAgentPanel.active"])
    end)

    it("W7. the Deck Workshop's pairing has the same card (and a title of its own, not Hard's)", function()
        AL.open_panel("analysis", "Red")
        assert.are.equal("Deck Workshop: pair with Claude", attrs["engineAgentPanelTitle.text"])
        AL._permission_hint_check(AL._watch_id)
        assert.is_true(card_up())
        reply(last("/pair_request"), 200, { ok = true })
        assert.is_true(panel_back())
    end)

    it("W8. two seated: only Red answers the agent's panels, the card's Back too", function()
        State.hot_seat = false
        _G.setupVsAgent({ color = "Red" })
        AL._permission_hint_check(AL._watch_id)
        _G.onPairWaitBack({ color = "Blue" })
        assert.is_true(card_up())
        _G.onPairWaitBack({ color = "Red" })
        assert.is_true(panel_back())
    end)

    -- AMENDED S410: the 1.5 s card's timer only while the address has not answered, the timeout only once it has
    it("W9. a request's timers: the card's while pending, the timeout once the address answered", function()
        _G.setupVsAgent({ color = "Red" })
        local function names()
            local n = {}
            for _, c in ipairs(AL.chains) do
                if c.live then
                    n[c.name] = true
                end
            end
            return n
        end
        assert.is_true(names().permission_hint == true)
        assert.is_nil(names().pair_timeout)
        -- the answer ends it
        reply(last("/pair_request"), 200, { ok = true })
        for _, c in ipairs(AL.chains) do
            assert.is_false(c.live and (c.name == "permission_hint" or c.name == "pair_timeout"), c.name)
        end
        -- the address answered: a Pair has the timeout and no card timer; its answer ends it
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        assert.is_nil(names().permission_hint)
        assert.is_true(names().pair_timeout == true)
        reply(last("/pair"), 403, { tries_left = 4 })
        assert.is_nil(names().pair_timeout)
    end)
    it("W10. the timeout never writes over a line that says something else (why the panel opened)", function()
        AL.open_panel("start", "Red")
        local id = AL._watch_id
        AL.reason = "the bridge no longer knows this table: type the new code it shows"
        AL._permission_hint_check(id)
        assert.is_true(card_up())
        -- AMENDED S410: the card goes with the address's answer (the timeout does not count while pending)
        assert.is_false(AL._pair_timeout_check(id))
        AL._host_answered()
        assert.is_true(panel_back())
        assert.is_false(AL._pair_timeout_check(id))
        assert.is_truthy(AL.reason:find("no longer knows", 1, true))
    end)

    it("W11. the pairing's lines name the Deck Workshop (S383 rename) and the style labels (S384)", function()
        local said = {}
        stub(_G, "printToAll", function(msg)
            said[#said + 1] = tostring(msg)
        end)
        AL.purpose = "analysis"
        AL._on_paired_analysis()
        assert.is_truthy(table.concat(said, "|"):find("Deck Workshop", 1, true))
        assert.is_nil(table.concat(said, "|"):find("Analyser", 1, true))
        assert.are.equal("Base", AL.style_label("official"))
        -- AMENDED S407: the two Strategists by their makers; the box-deck Strategist left the menu (shown as sent)
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Strategist (recommended list)", AL.style_label("malelab"))
        assert.are.equal("Strategist (Malediction Stats)", AL.style_label("mstats"))
        assert.are.equal("strategist", AL.style_label("strategist"))
        assert.are.equal("weird", AL.style_label("weird"))
    end)
end)

describe("S383 R2 (second review, C): the pairing timeout found live", function()
    local TOK = "tok_S383_R2_0123456789abcdef"

    -- AMENDED S410: the Pair is pressed while the permission is pending (the card up); then the address answers
    -- (the held code request), which takes the card down and starts the Pair's timeout
    local function held_pair()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        local probe = last("/pair_request")
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        local id = AL._watch_id
        AL._permission_hint_check(id)
        assert.is_true(card_up())
        reply(probe, 200, { ok = true })
        assert.is_true(panel_back())
        return id
    end

    it("R1. the panel comes back with the typed code still in the field (timeout and Back alike)", function()
        local id = held_pair()
        attrs["engineAgentCodeInput.text"] = nil
        assert.is_true(AL._pair_timeout_check(id))
        assert.is_true(panel_back())
        assert.are.equal("654321", attrs["engineAgentCodeInput.text"])
        AL._permission_hint_check(AL._watch_id)
    end)

    it("R2. the no-answer line is the panel's top line, help open or closed; the reason line is left empty", function()
        local id = held_pair()
        AL.help_open = true
        AL._pair_timeout_check(id)
        assert.are.equal(AL.PAIR_TIMEOUT_LINE, attrs["engineAgentPanelText.text"])
        assert.are.equal("", attrs["engineAgentPanelReason.text"])
        AL.toggle_help()
        assert.are.equal(AL.PAIR_TIMEOUT_LINE, attrs["engineAgentPanelText.text"])
        -- an answer puts the usual line back
        reply(last("/pair"), 403, { tries_left = 3 })
        assert.are.equal(AL.PANEL_LINE, attrs["engineAgentPanelText.text"])
        assert.truthy(attrs["engineAgentPanelReason.text"]:find("wrong code", 1, true))
    end)

    it("R3. Pair works again after the timeout; and the held answer, if it succeeds first, pairs", function()
        local id = held_pair()
        AL._pair_timeout_check(id)
        assert.are.equal("unpaired", AL.state)
        reply(last("/pair"), 200, { ok = true, token = TOK, protocol = 1 })
        assert.is_true(AL.paired())
        assert.are.equal("false", attrs["engineAgentPanel.active"])
    end)

    it("R4. a newer Pair supersedes the held one: its late success is ignored", function()
        local id = held_pair()
        local old = last("/pair")
        AL._pair_timeout_check(id)
        _G.onAgentPair(nil)
        assert.are.equal("pairing", AL.state)
        reply(old, 200, { ok = true, token = TOK, protocol = 1 })
        assert.is_false(AL.paired())
        assert.are.equal("pairing", AL.state)
    end)

    it("R5. Cancel supersedes it: a late success pairs nothing (a menu start, and a reloaded game's panel)", function()
        local id = held_pair()
        local old = last("/pair")
        AL._pair_timeout_check(id)
        _G.onAgentCancel(nil)
        reply(old, 200, { ok = true, token = TOK, protocol = 1 })
        assert.is_false(AL.paired())
        -- a reloaded game's panel: Cancel keeps the seat waiting, and drops the held /pair too
        AL.reset()
        -- (AMENDED S410: the address has answered, so the timeout counts)
        AL.host_ok = true
        AL.state = "unpaired"
        AL.purpose = "reload"
        AL.open_panel("reload")
        _G.onAgentCodeChanged(nil, "111222")
        _G.onAgentPair(nil)
        local r = last("/pair")
        AL._pair_timeout_check(AL._watch_id)
        _G.onAgentCancel(nil)
        reply(r, 200, { ok = true, token = TOK, protocol = 1 })
        assert.is_false(AL.paired())
        assert.are.equal("unpaired", AL.state)
    end)
end)
