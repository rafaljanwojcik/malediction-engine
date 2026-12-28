-- S3 (the Decks screen; docs/dev/agent_bridge.md "The opponent style"): the Hard opponent's style reaches the
-- connector. AgentLink.send_setup(style, seeker_key, deck) posts /setup {game_id, style, seeker, deck = {kind, name}}
-- once the link is paired and its hello done (else after the next hello); the reply's `game_plan` sets AL.plan_on as
-- the hello's does. No agent game: nothing is kept or sent. A failed post is tried again until the connector answers
-- (U7); an older connector (404): the defaults stay, at most one chat line. AgentLink.setup_settled() tells the Decks
-- screen whether to hold Start. The UI calls the hook AgentLink.on_hard_style_ready (the Ready of the Hard opponent's
-- half). Also: one pairing per session (the menu's Hard on a kept link). The connector's half is
-- scripts/agent_bridge/tests/test_style_setup.py. The harness is spec/s285_agent_planning_step_spec.lua's.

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.convoke")
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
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

local PRISTINE_EVENTS = Events.snapshot()

local TOKEN = "tok_S3_setup_secret_0123456789abcdef"

local saved = {}
local said
local web

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function install_web()
    web = { reqs = {} }
    _G.WebRequest = {
        custom = function(url, _method, _download, data, headers, cb)
            local r = {
                url = url,
                data = data,
                headers = headers or {},
                cb = cb,
                route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$"),
            }
            r.body = AgentLink.decode(data)
            table.insert(web.reqs, r)
            return {}
        end,
    }
end

local function last(route)
    local l = nil
    for _, r in ipairs(web.reqs) do
        if not r.done and r.route == route then
            l = r
        end
    end
    return l
end

local function count(route)
    local n = 0
    for _, r in ipairs(web.reqs) do
        if r.route == route then
            n = n + 1
        end
    end
    return n
end

local function reply(r, code, body)
    assert(r, "no such request")
    assert(not r.done, "a request is answered once")
    r.done = true
    local text = type(body) == "table" and AgentView.json(body) or body
    r.cb({ is_done = true, is_error = code >= 400, response_code = code, text = text or "" })
end

---The menu's Hard start: pair, then the connector's hello (`hello` extra fields: game_plan, ...).
local function pair_from_menu(hello)
    stub(Setup, "start_standard", function() end)
    _G.setupVsAgent({ color = "Red" })
    _G.onAgentCodeChanged(nil, "123456")
    _G.onAgentPair(nil)
    reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
    local body = { ok = true, agent = "connected", resumed = false }
    for k, v in pairs(hello or {}) do
        body[k] = v
    end
    reply(last("/hello"), 200, body)
    Bot.stop()
    State.set_bot_driving(true)
end

local function agent_lines()
    local n = 0
    for _, s in ipairs(said) do
        if s:find("[Agent]", 1, true) and s:find("style", 1, true) then
            n = n + 1
        end
    end
    return n
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Flow._record = nil
    State._decision_auto_resolver = nil
    Bot._remote_reset()
    Bot._levels = {}
    Bot.vs_bot = false
    State.bot_players = {}
    State.remote_players = {}
    install_web()
    AgentLink.reset()
    AgentLink._parked = {}
    AgentLink.plan_told = {}
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(_G.UI, "setAttribute", function() end)
end)

after_each(function()
    AgentLink.reset()
    AgentLink._parked = {}
    AgentLink.plan_told = {}
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    Bot._levels = {}
    Bot.vs_bot = false
    Bot.remote_sink = nil
    Bot.remote_options = nil
    Bot._remote_reset()
    State.bot_players = {}
    State.remote_players = {}
end)

describe("S3 AgentLink.send_setup", function()
    it("sends nothing while the link is not paired", function()
        assert.is_false(AgentLink.send_setup("strategist", "griza", { kind = "official", name = "box" }))
        assert.are.equal(0, count("/setup"))
        assert.are.equal(0, #said)
    end)

    it("posts the route with the token, the game and the deck, and takes game_plan from the reply", function()
        pair_from_menu()
        assert.is_false(AgentLink.plan_on)
        assert.is_true(AgentLink.send_setup("strategist", "griza", { kind = "official", name = "box", cards = { 1 } }))
        local r = last("/setup")
        assert.is_not_nil(r)
        assert.are.equal("Bearer " .. TOKEN, r.headers.Authorization)
        assert.are.equal(AgentLink.game_id, r.body.game_id)
        assert.are.equal("strategist", r.body.style)
        assert.are.equal("griza", r.body.seeker)
        assert.are.same({ kind = "official", name = "box" }, r.body.deck)
        assert.are.equal(AgentLink.VM, r.body.vm)
        reply(r, 200, { ok = true, style = "strategist", game_plan = true })
        assert.is_true(AgentLink.plan_on)
        assert.are.equal(0, agent_lines())
    end)

    it("a style without the game plan turns the hello's switch off", function()
        pair_from_menu({ game_plan = true })
        assert.is_true(AgentLink.plan_on)
        AgentLink.send_setup("official", "griza", { kind = "official", name = "box" })
        reply(last("/setup"), 200, { ok = true, style = "official", game_plan = false })
        assert.is_false(AgentLink.plan_on)
    end)

    it("a refused (unknown) style plays what the reply says, with one chat line", function()
        pair_from_menu({ game_plan = true })
        AgentLink.send_setup("aggro", "griza", nil)
        assert.is_nil(last("/setup").body.deck)
        reply(last("/setup"), 400, { ok = false, style = "official", game_plan = false, error = "unknown style" })
        assert.is_false(AgentLink.plan_on)
        assert.are.equal(1, agent_lines())
        assert.are.equal("paired", AgentLink.state)
    end)

    it("an older connector (404) leaves the defaults and says it once", function()
        pair_from_menu({ game_plan = true })
        AgentLink.send_setup("mstats", "thundersteps", { kind = "community", name = "veloma-oct-2026" })
        reply(last("/setup"), 404, { error = "no such route" })
        assert.is_true(AgentLink.plan_on, "the hello's switch stays")
        assert.are.equal(1, agent_lines())
        assert.are.equal("paired", AgentLink.state)
        AgentLink.send_setup("mstats", "thundersteps", { kind = "community", name = "veloma-oct-2026" })
        reply(last("/setup"), 404, { error = "no such route" })
        assert.are.equal(1, agent_lines(), "one line at most")
    end)

    it("an older connector and the official style say nothing", function()
        pair_from_menu()
        AgentLink.send_setup("official", "griza", { kind = "official", name = "box" })
        reply(last("/setup"), 404, { error = "no such route" })
        assert.are.equal(0, agent_lines())
        assert.is_false(AgentLink.plan_on)
    end)

    it("no reply at all (the connector gone) changes nothing and never throws", function()
        pair_from_menu({ game_plan = true })
        AgentLink.send_setup("strategist", "griza", nil)
        reply(last("/setup"), 0, nil)
        assert.is_true(AgentLink.plan_on)
        assert.are.equal(0, agent_lines())
        assert.are.equal("pending", (AgentLink.setup_settled()), "retried, not given up after one failure")
    end)

    it("a reply from a link that was dropped meanwhile is ignored", function()
        pair_from_menu()
        AgentLink.send_setup("strategist", "griza", nil)
        local r = last("/setup")
        AgentLink.reset()
        reply(r, 200, { ok = true, style = "strategist", game_plan = true })
        assert.is_false(AgentLink.plan_on)
    end)

    it("the UI's hook is the sender", function()
        pair_from_menu()
        assert.is_true(AgentLink.on_hard_style_ready("strategist", "griza", { kind = "official", name = "box" }))
        assert.are.equal("strategist", last("/setup").body.style)
    end)
end)

-- U7 / owner (2026-12-28, 3): the style is sent until the connector acknowledges it; AgentLink.setup_settled() tells
-- the Decks screen whether to hold Start (lua/decks_ui.lua D.style_state); a reload re-sends the saved style (U22).
describe("S3 the style send is retried until acknowledged (U7)", function()
    local function failed_tries(n, code)
        for _ = 1, n do
            reply(last("/setup"), code or 0, nil)
            AgentLink.run_parked()
        end
    end

    it("says nothing is wanted before a style was picked", function()
        pair_from_menu()
        assert.are.equal("none", (AgentLink.setup_settled()))
    end)

    it("retries a failed post a bounded number of times, then reports it failed, then keeps trying slowly", function()
        pair_from_menu()
        assert.is_true(AgentLink.send_setup("strategist", "griza", { kind = "official", name = "Official" }))
        assert.are.equal("pending", (AgentLink.setup_settled()))
        failed_tries(AgentLink.SETUP_TRIES - 1)
        assert.are.equal(AgentLink.SETUP_TRIES, count("/setup"), "each failure is tried again")
        assert.are.equal("pending", (AgentLink.setup_settled()))
        reply(last("/setup"), 503, nil)
        local st, why = AgentLink.setup_settled()
        assert.are.equal("failed", st)
        assert.is_string(why)
        assert.are.equal(1, agent_lines(), "one chat line when it is given up")
        -- the slow retry: the style is still the one wanted for this game
        AgentLink.run_parked()
        assert.are.equal(AgentLink.SETUP_TRIES + 1, count("/setup"))
        assert.are.equal("strategist", last("/setup").body.style)
        reply(last("/setup"), 200, { ok = true, style = "strategist", game_plan = true })
        assert.are.equal("ok", (AgentLink.setup_settled()))
        assert.is_true(AgentLink.plan_on)
    end)

    it("a post that never calls back counts as a failed try (the timeout)", function()
        pair_from_menu()
        AgentLink.send_setup("mstats", "thundersteps", { kind = "community", name = "veloma-oct-2026" })
        local first = last("/setup")
        AgentLink.run_parked() -- the timeout: the retry is set
        AgentLink.run_parked() -- the retry
        assert.are.equal(2, count("/setup"))
        -- a late answer to the first post is not this send's
        reply(first, 200, { ok = true, style = "official", game_plan = true })
        assert.is_false(AgentLink.plan_on)
        assert.are.equal("pending", (AgentLink.setup_settled()))
        reply(last("/setup"), 200, { ok = true, style = "mstats", game_plan = false })
        assert.are.equal("ok", (AgentLink.setup_settled()))
    end)

    it("a 409 and a 5xx are tried again too", function()
        pair_from_menu()
        AgentLink.send_setup("strategist", "griza", nil)
        reply(last("/setup"), 409, { error = "not the connected game" })
        AgentLink.run_parked()
        assert.are.equal(2, count("/setup"))
        reply(last("/setup"), 500, nil)
        AgentLink.run_parked()
        assert.are.equal(3, count("/setup"))
    end)

    it("settles ok on 200 and 400, failed on a 404 of a non-official style, ok on a 404 of official", function()
        pair_from_menu()
        AgentLink.send_setup("aggro", "griza", nil)
        reply(last("/setup"), 400, { ok = false, style = "official", game_plan = false })
        assert.are.equal("ok", (AgentLink.setup_settled()))
        AgentLink.send_setup("mstats", "griza", nil)
        reply(last("/setup"), 404, { error = "no such route" })
        assert.are.equal("failed", (AgentLink.setup_settled()))
        AgentLink.run_parked()
        assert.are.equal(2, count("/setup"), "an older connector is never asked again")
        AgentLink.send_setup("official", "griza", nil)
        reply(last("/setup"), 404, { error = "no such route" })
        assert.are.equal("ok", (AgentLink.setup_settled()))
    end)

    it("a 401 (the connector no longer knows this table) fails it and opens the pairing panel", function()
        pair_from_menu()
        AgentLink.send_setup("strategist", "griza", nil)
        reply(last("/setup"), 401, { error = "missing or wrong token" })
        local st, why = AgentLink.setup_settled()
        assert.are.equal("failed", st)
        assert.is_truthy(tostring(why):find("pair again", 1, true))
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_true(AgentLink.panel_open)
    end)

    it("a style picked before the hello is done is sent once the hello is done", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
        assert.is_true(AgentLink.on_hard_style_ready("strategist", "griza", { kind = "official", name = "Official" }))
        assert.are.equal(0, count("/setup"))
        assert.are.equal("pending", (AgentLink.setup_settled()))
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false })
        Bot.stop()
        State.set_bot_driving(true)
        assert.are.equal(1, count("/setup"))
        assert.are.equal(AgentLink.game_id, last("/setup").body.game_id)
    end)

    it("every later hello of the same game sends it again (a re-pairing, a restarted connector)", function()
        pair_from_menu()
        AgentLink.send_setup("strategist", "griza", { kind = "official", name = "Official" })
        reply(last("/setup"), 200, { ok = true, style = "strategist", game_plan = true })
        AgentLink._hello()
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false })
        assert.are.equal(2, count("/setup"))
        assert.are.equal("strategist", last("/setup").body.style)
    end)

    it("never sends the style of another game", function()
        pair_from_menu()
        AgentLink.send_setup("strategist", "griza", nil)
        reply(last("/setup"), 200, { ok = true, style = "strategist", game_plan = true })
        AgentLink.game_id = "gAnotherGame9"
        AgentLink._hello()
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false })
        assert.are.equal(1, count("/setup"))
        assert.are.equal("none", (AgentLink.setup_settled()))
        assert.are.same({}, AgentLink.save_fields())
    end)

    it("a later call for the same game replaces the style wanted (the box-deck fallback, U21)", function()
        pair_from_menu()
        AgentLink.send_setup("mstats", "thundersteps", { kind = "community", name = "veloma-oct-2026" })
        local first = last("/setup")
        AgentLink.on_hard_style_ready("mstats", "thundersteps", { kind = "official", name = "Official" })
        reply(first, 200, { ok = true, style = "mstats", game_plan = false })
        assert.are.equal("pending", (AgentLink.setup_settled()), "the first post's answer is not the second's")
        assert.are.same({ kind = "official", name = "Official" }, last("/setup").body.deck)
        reply(last("/setup"), 200, { ok = true, style = "mstats", game_plan = false })
        assert.are.equal("ok", (AgentLink.setup_settled()))
    end)

    it("the save carries the style, and a reloaded game sends it after its pairing (U22)", function()
        pair_from_menu()
        AgentLink.send_setup("strategist", "griza", { kind = "community", name = "pat-sept-2026" })
        reply(last("/setup"), 200, { ok = true, style = "strategist", game_plan = true })
        local gid = AgentLink.game_id
        local rec = AgentLink.save_fields()
        assert.are.same({
            setup_style = "strategist",
            setup_seeker = "griza",
            setup_deck_kind = "community",
            setup_deck_name = "pat-sept-2026",
        }, rec)
        local rr = { seat = "player2", game_id = gid }
        for k, v in pairs(rec) do
            rr[k] = v
        end
        AgentLink.after_load(rr)
        assert.are.equal("pending", (AgentLink.setup_settled()))
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false })
        local r = last("/setup")
        assert.is_not_nil(r)
        assert.are.equal(gid, r.body.game_id)
        assert.are.equal("strategist", r.body.style)
        assert.are.same({ kind = "community", name = "pat-sept-2026" }, r.body.deck)
    end)

    it(
        "R-CONN-1: the game's save (Bot.save_fields' bot_remote) carries the style, and its reload wants it again",
        function()
            pair_from_menu()
            AgentLink.send_setup("strategist", "griza", { kind = "community", name = "pat-sept-2026" })
            reply(last("/setup"), 200, { ok = true, style = "strategist", game_plan = true })
            local gid = AgentLink.game_id
            local rr = Bot.save_fields().bot_remote
            assert.is_table(rr)
            assert.are.equal("player2", rr.seat)
            assert.are.equal(gid, rr.game_id)
            assert.are.equal("strategist", rr.setup_style)
            assert.are.equal("griza", rr.setup_seeker)
            assert.are.equal("community", rr.setup_deck_kind)
            assert.are.equal("pat-sept-2026", rr.setup_deck_name)
            AgentLink.after_load(rr)
            assert.are.equal("pending", (AgentLink.setup_settled()))
            assert.are.equal("strategist", AgentLink.setup_want.style)
        end
    )

    it(
        "R-CONN-1: no style wanted: the save's record holds no style field; a failing save_fields never breaks it",
        function()
            pair_from_menu()
            local rr = Bot.save_fields().bot_remote
            assert.is_table(rr)
            assert.is_nil(rr.setup_style)
            stub(AgentLink, "save_fields", function()
                error("boom")
            end)
            rr = Bot.save_fields().bot_remote
            assert.are.equal("player2", rr.seat)
        end
    )

    it("a save record that is not a style is ignored", function()
        AgentLink.after_load({ seat = "player2", game_id = "gS3reload1", setup_style = "a b<c>", setup_seeker = 5 })
        assert.are.equal("none", (AgentLink.setup_settled()))
    end)
end)

-- Owner (2026-12-28, 1): one pairing per session. The menu's Hard start after the Deck Analyser was paired (or a
-- finished agent game) reuses the live link: no new code is asked for.
describe("S3 one pairing per session", function()
    local function pair_for_analysis()
        AgentLink.open_panel("analysis", "Red")
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
    end

    it("the Hard start after the analyser's pairing asks for no code", function()
        pair_for_analysis()
        assert.is_true(AgentLink.paired())
        local codes = count("/pair_request")
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal(codes, count("/pair_request"), "no fresh code asked for")
        assert.are.equal(1, count("/pair"))
        local h = last("/hello")
        assert.is_not_nil(h, "the game says hello on the kept token")
        assert.are.equal("Bearer " .. TOKEN, h.headers.Authorization)
        assert.are.equal(AgentLink.game_id, h.body.game_id)
        reply(h, 200, { ok = true, agent = "connected", resumed = false })
        Bot.stop()
        State.set_bot_driving(true)
        assert.is_true(AgentLink.hello_done)
        assert.is_true(State.is_remote("player2"))
    end)

    it("a finished agent game keeps the link: the analyser and the next Hard game need no code", function()
        pair_from_menu()
        local g1 = AgentLink.game_id
        AgentLink._queue_bye({ game_id = g1, reason = "over" }, true)
        reply(last("/bye"), 200, { ok = true })
        assert.is_true(AgentLink.paired(), "the token is kept after the end")
        assert.is_nil(AgentLink.game_id)
        local codes = count("/pair_request")
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal(codes, count("/pair_request"))
        local h = last("/hello")
        assert.is_not_nil(h)
        assert.are_not.equal(g1, h.body.game_id, "a new game")
    end)

    it("a bye the connector did not answer drops the link (nothing live to keep)", function()
        pair_from_menu()
        AgentLink._queue_bye({ game_id = AgentLink.game_id, reason = "over" }, true)
        reply(last("/bye"), 401, { error = "missing or wrong token" })
        assert.is_false(AgentLink.paired())
    end)

    it("a kept link the connector no longer knows opens the pairing panel", function()
        pair_for_analysis()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        reply(last("/hello"), 401, { error = "missing or wrong token" })
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_true(AgentLink.panel_open)
    end)

    it("a kept link with no connector answering opens the pairing panel and says why", function()
        pair_for_analysis()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        reply(last("/hello"), 0, nil)
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_true(AgentLink.panel_open)
        assert.is_truthy(tostring(AgentLink.reason):find("no agent bridge answers", 1, true))
    end)
end)
