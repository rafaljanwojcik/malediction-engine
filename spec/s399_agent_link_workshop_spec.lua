-- S399 (the Deck Workshop's link): AgentLink.workshop_ask posts POST /workshop { req_id = "w" .. n, seeker, cards,
-- analysis, candidates <= 3 } with the pairing's token and no game id, then asks POST /workshop_result { req_id } on
-- its own lane (never the game pump) until the agent's answer is done or refused, the request failed, or the
-- Workshop closed (AgentLink.workshop_cancel). on_state(state, data) is told "sent", "pending", "done" (the swaps
-- turned into { out = {name, n}, ["in"] = {name, n} }), "refused" and "failed". A reply is bounded
-- (AgentLink.MAX_WORKSHOP_REPLY), decoded over frames, and a stale one is dropped. Nothing here touches a game. The
-- connector's half is scripts/agent_bridge/tests/test_http_workshop.py and test_mcp_workshop.py.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.agent_view")
require("lua.agent_link")

local AL = AgentLink
local TOKEN = "tok_S399_workshop_secret_0123456789"

local web
local told
local saved = {}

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
            r.body = AL.decode(data)
            table.insert(web.reqs, r)
            return {}
        end,
    }
end

local function open(route)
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

---Paired the way the Workshop is: the menu's Deck Workshop card (purpose "analysis"), the code, the token.
local function pair()
    AL.open_panel("analysis", "Red")
    AL.typed = "123456"
    assert.is_true(AL.pair("123456"))
    reply(open("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
    assert.are.equal("paired", AL.state)
end

local function on_state(state, data)
    told[#told + 1] = { state = state, data = data }
end

local function states()
    local out = {}
    for _, t in ipairs(told) do
        out[#out + 1] = t.state
    end
    return out
end

local CARDS = { ["Ashen Dread"] = 3, ["Bloodmoon Hunter"] = 2 }
local CANDS = {
    { seeker = "polinore", kind = "community", name = "a", source = "s", cards = { X = 3 }, why = { "one" } },
    { seeker = "morrida", kind = "ranked", name = "b", source = "s", cards = { Y = 3 }, why = {} },
    { seeker = "londriel", kind = "ranked", name = "c", source = "s", cards = { Z = 3 }, why = {} },
    { seeker = "liena", kind = "ranked", name = "d", source = "s", cards = { W = 3 }, why = {} },
}

local function req(analysis)
    return { seeker = "thundersteps", cards = CARDS, analysis = analysis, candidates = CANDS }
end

---Ask, and answer the /workshop post.
local function ask_sent(listening)
    local rid = AL.workshop_ask(req({}), on_state)
    reply(open("/workshop"), 200, { ok = true, req_id = rid, agent_listening = listening ~= false })
    return rid
end

local DONE = {
    state = "done",
    analysis = {
        well = { "fast units", "good curve" },
        open = { "one swift" },
        comment = "a plain comment",
        swaps = { { out_card = "Ashen Dread", out_n = 1, in_card = "Bloodmoon Hunter", in_n = 1 } },
    },
    counter = {
        seeker = "polinore",
        based_on = 1,
        name = "a (adapted)",
        kind = "community",
        cards = { X = 3, V = 2 },
        why = { "beats fast units" },
    },
}

local function done_for(rid)
    local t = {}
    for k, v in pairs(DONE) do
        t[k] = v
    end
    t.req_id = rid
    return t
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    install_web()
    AL.reset()
    AL._parked = {}
    AL.workshop_cancel()
    told = {}
    stub(_G, "printToAll", function() end)
    stub(_G.UI, "setAttribute", function() end)
end)

after_each(function()
    AL.workshop_cancel()
    AL.reset()
    AL._parked = {}
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
end)

describe("S399 AgentLink.workshop_ask: the request", function()
    it("not paired: nothing is sent and on_state says failed / not_paired", function()
        assert.is_false(AL.workshop_paired())
        assert.is_nil(AL.workshop_ask(req({}), on_state))
        assert.are.equal(0, count("/workshop"))
        assert.are.same({ "failed" }, states())
        assert.are.equal("not_paired", told[1].data.reason)
        assert.are.equal(AL.WORKSHOP_TEXT.not_paired, AL.workshop_text("failed", told[1].data))
    end)

    it("paired: the body, the token, no game id, at most three candidates, an empty analysis as []", function()
        pair()
        assert.is_true(AL.workshop_paired())
        local rid = AL.workshop_ask(req({}), on_state)
        local r = open("/workshop")
        assert.is_truthy(r)
        assert.are.equal("Bearer " .. TOKEN, r.headers.Authorization)
        assert.are.equal("application/json", r.headers["Content-Type"])
        assert.are.equal(rid, r.body.req_id)
        -- (fix round) "w<n>-<this VM's tag>": unique per Lua VM, within the connector's [A-Za-z0-9_.:-]{1,64}
        assert.is_truthy(rid:match("^w%d+%-[%w]+$"), rid)
        assert.is_true(#rid <= 64)
        assert.are.equal(AL.VM, r.body.vm)
        assert.are.equal("thundersteps", r.body.seeker)
        assert.are.same(CARDS, r.body.cards)
        assert.is_nil(r.body.game_id)
        assert.are.equal(3, #r.body.candidates)
        assert.are.equal("londriel", r.body.candidates[3].seeker)
        assert.is_truthy(r.data:find('"analysis":[]', 1, true))
        -- the caller's tables are not changed
        assert.are.equal(4, #CANDS)
        assert.is_nil(CARDS.protocol)
        -- nothing of a game: no hello, poll, decision, setup
        for _, route in ipairs({ "/hello", "/poll", "/decision", "/setup", "/bye" }) do
            assert.are.equal(0, count(route), route)
        end
    end)

    it("the req_id counts up per ask", function()
        pair()
        local a = AL.workshop_ask(req({}), on_state)
        local b = AL.workshop_ask(req({}), on_state)
        assert.are.equal(tonumber(a:match("^w(%d+)")) + 1, tonumber(b:match("^w(%d+)")))
        assert.are.equal(a:match("%-(.+)$"), b:match("%-(.+)$"), "the same VM's tag")
    end)

    it("(fix round) the req_id is unique per Lua VM: a TTS reload's first request is not the old w1", function()
        pair()
        local vm = AL.VM
        local n = AL.ws.n
        local ok, err = pcall(function()
            AL.ws.n = 0
            local a = AL.workshop_ask(req({}), on_state)
            -- a reload: a new VM (AL.vm_token), its own count from 0
            AL.VM = vm .. "-reloaded"
            AL.ws.n = 0
            local b = AL.workshop_ask(req({}), on_state)
            assert.are.equal("w1", a:match("^(w%d+)"))
            assert.are.equal("w1", b:match("^(w%d+)"))
            assert.are_not.equal(a, b)
            for _, id in ipairs({ a, b }) do
                assert.is_truthy(id:match("^[A-Za-z0-9_.:-]+$"), id)
                assert.is_true(#id <= 64)
            end
        end)
        AL.VM = vm
        AL.ws.n = n
        assert.is_true(ok, tostring(err))
    end)

    it("an analysis too long for the connector goes without its card lists, else as none", function()
        pair()
        local cards = {}
        for i = 1, 600 do
            cards[i] = "Some Long Card Name " .. i
        end
        local a = { total = 30, classes = { removal = { copies = 4, cards = cards } } }
        AL.workshop_ask(req(a), on_state)
        local body = open("/workshop").body
        assert.are.equal(30, body.analysis.total)
        assert.are.same({ copies = 4 }, body.analysis.classes.removal)
        assert.are.equal(600, #a.classes.removal.cards, "the caller's table is kept")
        AL.workshop_ask(req({ huge = string.rep("x", 9000) }), on_state)
        assert.is_truthy(open("/workshop").data:find('"analysis":[]', 1, true))
    end)

    it("a refused body fails with the connector's words; a 401 says not paired", function()
        pair()
        AL.workshop_ask(req({}), on_state)
        reply(open("/workshop"), 400, { ok = false, error = "seeker: unknown Seeker 'x'" })
        assert.are.same({ "failed" }, states())
        assert.are.equal("bad_request", told[1].data.reason)
        assert.are.equal("seeker: unknown Seeker 'x'", told[1].data.why)
        told = {}
        AL.workshop_ask(req({}), on_state)
        reply(open("/workshop"), 401, { error = "missing or wrong token" })
        assert.are.equal("not_paired", told[1].data.reason)
        assert.is_false(AL.workshop_active())
    end)
end)

describe("S399 AgentLink.workshop_ask: the result", function()
    it("sent, then the result is asked for with the req_id", function()
        pair()
        local rid = ask_sent(true)
        assert.are.same({ "sent" }, states())
        assert.is_true(told[1].data.agent_listening)
        assert.are.equal(AL.WORKSHOP_TEXT.sent_listening, AL.workshop_text("sent", told[1].data))
        local r = open("/workshop_result")
        assert.are.equal(rid, r.body.req_id)
        assert.are.equal("Bearer " .. TOKEN, r.headers.Authorization)
    end)

    it("not listening is said so", function()
        pair()
        ask_sent(false)
        assert.is_false(told[1].data.agent_listening)
        assert.are.equal(AL.WORKSHOP_TEXT.sent_not_listening, AL.workshop_text("sent", told[1].data))
    end)

    it("pending: told when it changes, asked again after the gap", function()
        pair()
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 200, { state = "pending", req_id = rid, attempts = 0, agent_listening = true })
        assert.are.same({ "sent", "pending" }, states())
        assert.is_nil(open("/workshop_result"), "the next ask waits for its timer")
        AL.run_parked()
        reply(open("/workshop_result"), 200, { state = "pending", req_id = rid, attempts = 0, agent_listening = true })
        assert.are.equal(2, #told, "the same pending is not told again")
        AL.run_parked()
        reply(
            open("/workshop_result"),
            200,
            { state = "pending", req_id = rid, attempts = 1, agent_listening = true, why = { "a line too long" } }
        )
        assert.are.equal(3, #told)
        assert.are.equal(1, told[3].data.attempts)
        assert.are.same({ "a line too long" }, told[3].data.why)
        assert.are.equal(AL.WORKSHOP_TEXT.pending_retry, AL.workshop_text("pending", told[3].data))
        assert.is_true(AL.workshop_active())
    end)

    it("done: the answer in the Workshop's shape, and polling stops", function()
        pair()
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 200, done_for(rid))
        assert.are.same({ "sent", "done" }, states())
        local d = told[2].data
        assert.are.same({ "fast units", "good curve" }, d.analysis.well)
        assert.are.same({ "one swift" }, d.analysis.open)
        assert.are.equal("a plain comment", d.analysis.comment)
        local s = d.analysis.swaps[1]
        assert.are.equal("Ashen Dread", s.out.name)
        assert.are.equal(1, s.out.n)
        assert.are.equal("Ashen Dread", s.out[1])
        assert.are.equal(1, s.out[2])
        assert.are.equal("Bloodmoon Hunter", s["in"].name)
        assert.are.equal(1, s["in"][2])
        assert.are.same({ X = 3, V = 2 }, d.counter.cards)
        assert.are.equal("polinore", d.counter.seeker)
        assert.are.equal(1, d.counter.based_on)
        assert.are.equal("a (adapted)", d.counter.name)
        assert.are.equal("community", d.counter.kind)
        assert.are.same({ "beats fast units" }, d.counter.why)
        assert.is_false(AL.workshop_active())
        AL.run_parked()
        assert.is_nil(open("/workshop_result"))
    end)

    it("done with fields of the wrong type: they are dropped, never used", function()
        pair()
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 200, {
            state = "done",
            req_id = rid,
            analysis = { well = { 5, "ok" }, open = "x", comment = 3, swaps = { { out_card = "A", out_n = "9x" } } },
            counter = { seeker = 1, cards = { A = 99, B = 2 }, why = { { "nested" } } },
        })
        local d = told[2].data
        assert.are.same({ "ok" }, d.analysis.well)
        assert.are.same({}, d.analysis.open)
        assert.are.equal("", d.analysis.comment)
        assert.are.same({}, d.analysis.swaps)
        assert.are.same({ B = 2 }, d.counter.cards)
        assert.is_nil(d.counter.seeker)
        assert.are.same({}, d.counter.why)
    end)

    it("refused: the reasons", function()
        pair()
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 200, { state = "refused", req_id = rid, why = { "too long", "not legal" } })
        assert.are.same({ "sent", "refused" }, states())
        assert.are.same({ "too long", "not legal" }, told[2].data.why)
        assert.are.equal(AL.WORKSHOP_TEXT.refused, AL.workshop_text("refused", told[2].data))
        assert.is_false(AL.workshop_active())
    end)

    it("unknown (the connector no longer holds it): failed", function()
        pair()
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 200, { state = "unknown", req_id = rid })
        assert.are.equal("failed", told[2].state)
        assert.are.equal("failed", told[2].data.reason)
    end)

    it("a reply over the bound is never decoded: failed", function()
        pair()
        local rid = ask_sent(true)
        local big = AgentView.json(done_for(rid))
        big = big:sub(1, -2) .. ',"pad":"' .. string.rep("x", AL.MAX_WORKSHOP_REPLY) .. '"}'
        stub(AL, "decode_async", function()
            error("a reply over the bound must not be decoded")
        end)
        reply(open("/workshop_result"), 200, big)
        assert.are.equal("failed", told[2].state)
    end)

    it("the reply is decoded over frames, never in its callback", function()
        pair()
        local rid = ask_sent(true)
        local q = {}
        stub(AL, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        local saved_nodes = AL.DECODE_NODES
        AL.DECODE_NODES = 3
        reply(open("/workshop_result"), 200, done_for(rid))
        AL.DECODE_NODES = saved_nodes
        assert.are.same({ "sent" }, states(), "not decoded yet")
        assert.is_true(#q > 0)
        local g = 0
        while #q > 0 and g < 1000 do
            g = g + 1
            local fn = q[1]
            table.remove(q, 1)
            fn()
        end
        assert.are.same({ "sent", "done" }, states())
        assert.are.equal("a plain comment", told[2].data.analysis.comment)
    end)

    it("a stale reply is dropped: an older ask's /workshop and a result for another req_id", function()
        pair()
        AL.workshop_ask(req({}), on_state)
        local old = open("/workshop")
        local rid2 = AL.workshop_ask(req({}), on_state)
        local new = open("/workshop")
        assert.are_not.equal(old, new)
        reply(old, 200, { ok = true, req_id = "w0", agent_listening = true })
        assert.are.same({}, states(), "the older ask's reply is dropped")
        reply(new, 200, { ok = true, req_id = rid2, agent_listening = true })
        assert.are.same({ "sent" }, states())
        reply(open("/workshop_result"), 200, done_for("w-other"))
        assert.are.same({ "sent" }, states(), "a result for another request is not this one's")
        AL.run_parked()
        reply(open("/workshop_result"), 200, done_for(rid2))
        assert.are.same({ "sent", "done" }, states())
    end)

    it("cancel: nothing more is told or sent", function()
        pair()
        local rid = ask_sent(true)
        local r = open("/workshop_result")
        AL.workshop_cancel()
        assert.is_false(AL.workshop_active())
        reply(r, 200, done_for(rid))
        assert.are.same({ "sent" }, states())
        AL.run_parked()
        assert.is_nil(open("/workshop_result"))
        assert.are.equal(1, count("/workshop_result"))
    end)

    it("(fix round) cancel tells the connector, once, for a request that was sent", function()
        pair()
        AL.workshop_cancel()
        assert.are.equal(0, count("/workshop_cancel"), "nothing was sent: nothing to cancel")
        local rid = ask_sent(true)
        AL.workshop_cancel()
        assert.are.equal(1, count("/workshop_cancel"))
        local c = open("/workshop_cancel")
        assert.are.equal(rid, c.body.req_id)
        assert.are.equal(AL.VM, c.body.vm)
        assert.are.equal("Bearer " .. TOKEN, c.headers.Authorization)
        assert.is_nil(c.body.game_id)
        reply(c, 200, { ok = true, dropped = true })
        assert.are.same({ "sent" }, states(), "the cancel's reply tells the Workshop nothing")
        AL.workshop_cancel()
        assert.are.equal(1, count("/workshop_cancel"), "once")
        -- a request posted but not acknowledged yet is cancelled too; a new ask cancels nothing of its own
        local rid2 = AL.workshop_ask(req({}), on_state)
        AL.workshop_cancel()
        assert.are.equal(2, count("/workshop_cancel"))
        assert.are.equal(rid2, open("/workshop_cancel").body.req_id)
        -- not paired: nothing goes out
        AL.workshop_ask(req({}), on_state)
        AL.reset()
        AL.workshop_cancel()
        assert.are.equal(2, count("/workshop_cancel"))
    end)

    it("cancel while waiting for the next ask: the timer sends nothing", function()
        pair()
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 200, { state = "pending", req_id = rid, attempts = 0, agent_listening = true })
        AL.workshop_cancel()
        AL.run_parked()
        assert.are.equal(1, count("/workshop_result"))
    end)
end)

describe("S399 AgentLink.workshop_ask: transport failures", function()
    it("a network failure is retried with back-off, then failed", function()
        pair()
        ask_sent(true)
        for _ = 1, #AL.WORKSHOP_BACKOFF_S do
            reply(open("/workshop_result"), 0, nil)
            assert.is_true(AL.workshop_active())
            AL.run_parked()
        end
        reply(open("/workshop_result"), 0, nil)
        assert.are.equal("failed", told[#told].state)
        assert.are.equal("failed", told[#told].data.reason)
        assert.are.equal(AL.WORKSHOP_TEXT.failed, AL.workshop_text("failed", told[#told].data))
        AL.run_parked()
        assert.is_nil(open("/workshop_result"))
    end)

    it("a success between failures starts the count again", function()
        pair()
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 0, nil)
        AL.run_parked()
        reply(open("/workshop_result"), 200, { state = "pending", req_id = rid, attempts = 0, agent_listening = true })
        assert.are.equal(0, AL.ws.fails)
    end)

    it("a request whose callback never comes counts as a failure (the lane is never stuck)", function()
        pair()
        ask_sent(true)
        local r = open("/workshop_result")
        AL.run_parked() -- the watch timer fires: no callback came
        assert.is_true(AL.workshop_active())
        AL.run_parked() -- the back-off: asked again
        assert.are.equal(2, count("/workshop_result"))
        reply(r, 200, { state = "done", req_id = AL.ws.req_id })
        assert.are.equal(1, #told, "the abandoned request's late reply is dropped")
    end)

    it("still pending after WORKSHOP_TIMEOUT_S: failed / timeout", function()
        pair()
        local now = 1000
        stub(AL, "_ws_now", function()
            return now
        end)
        local rid = ask_sent(true)
        now = now + AL.WORKSHOP_TIMEOUT_S + 1
        reply(open("/workshop_result"), 200, { state = "pending", req_id = rid, attempts = 0, agent_listening = true })
        assert.are.equal("failed", told[#told].state)
        assert.are.equal("timeout", told[#told].data.reason)
        assert.are.equal(AL.WORKSHOP_TEXT.timeout, AL.workshop_text("failed", told[#told].data))
    end)

    it("a 401 on the result: not paired", function()
        pair()
        ask_sent(true)
        reply(open("/workshop_result"), 401, { error = "missing or wrong token" })
        assert.are.equal("not_paired", told[#told].data.reason)
    end)

    it("the link dropped while waiting: failed, and the paired flag goes", function()
        pair()
        ask_sent(true)
        AL.disarm()
        assert.is_false(AL.workshop_paired())
        assert.are.equal("failed", told[#told].state)
        assert.are.equal("not_paired", told[#told].data.reason)
    end)

    it("a re-pairing keeps the lane: the next ask carries the new token", function()
        pair()
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 200, { state = "pending", req_id = rid, attempts = 0, agent_listening = true })
        AL.state = "unpaired"
        assert.is_true(AL.pair("654321"))
        reply(open("/pair"), 200, { ok = true, token = TOKEN .. "2", protocol = 2 })
        AL.run_parked()
        local r = open("/workshop_result")
        assert.is_truthy(r)
        assert.are.equal("Bearer " .. TOKEN .. "2", r.headers.Authorization)
    end)
end)

describe("S399 the Workshop link touches no game", function()
    it("no game state, no game lane, no seat changes across a whole request", function()
        pair()
        local before = {
            game_id = AL.game_id,
            hello_done = AL.hello_done,
            polling = AL.polling,
            queue = #AL.queue,
            pending = State.pending_decision,
            remote = State.remote_players and next(State.remote_players),
            phase = State.phase,
            round = State.round,
        }
        local rid = ask_sent(true)
        reply(open("/workshop_result"), 200, { state = "pending", req_id = rid, attempts = 0, agent_listening = true })
        AL.run_parked()
        reply(open("/workshop_result"), 200, done_for(rid))
        local after = {
            game_id = AL.game_id,
            hello_done = AL.hello_done,
            polling = AL.polling,
            queue = #AL.queue,
            pending = State.pending_decision,
            remote = State.remote_players and next(State.remote_players),
            phase = State.phase,
            round = State.round,
        }
        assert.are.same(before, after)
        for _, route in ipairs({ "/hello", "/poll", "/decision", "/setup", "/bye", "/delivered" }) do
            assert.are.equal(0, count(route), route)
        end
    end)

    it("the texts are plain ASCII", function()
        for k, v in pairs(AL.WORKSHOP_TEXT) do
            assert.is_nil(v:find("[^\32-\126]"), k)
        end
    end)
end)
