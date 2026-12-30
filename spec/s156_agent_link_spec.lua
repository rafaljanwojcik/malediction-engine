-- S156 (stage 2 S-D): lua/agent_link.lua, the mod's link to the agent bridge, and its UI (docs/progress/phase_4f.md;
-- docs/dev/agent_bridge.md tasks 3 and 9).
--
-- The WebRequest here is a SCRIPTED fake: every request is recorded and stays open until the example replies to it
-- (TTS calls back asynchronously, once, with a request object: response_code, is_error, text). Nothing is replied
-- inline, so "one request in flight" and "nothing before pairing" are measurable.
--
-- Sections: J the reply decoder; P pairing; T the transport (lanes, failures, a lost token); D decisions through the
-- real engine (the body, a code, a stale answer, a value, a query); S the thinking line and the 90 s popup; M the
-- menu, the level words, the toggle; R the save and a reload.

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

local RAIDER = "Boneclaw Raider" -- 12 HP
local SECRET_HAND = "Healing Light" -- Red's hand: never in anything sent to the agent
local SECRET_DECK = "Diehard" -- Red's deck
local TOKEN = "tok_S156_secret_0123456789abcdef"

local saved = {}
local said
local attrs
local web

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

-- ---------------------------------------------------------------------------
-- The scripted WebRequest
-- ---------------------------------------------------------------------------

local function install_web()
    web = { reqs = {} }
    _G.WebRequest = {
        custom = function(url, method, download, data, headers, cb)
            local r = {
                url = url,
                method = method,
                download = download,
                data = data,
                headers = headers or {},
                cb = cb,
                route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$"),
            }
            r.body = AgentLink.decode(data)
            table.insert(web.reqs, r)
            return {}
        end,
        get = function()
            error("AgentLink must use WebRequest.custom only")
        end,
        post = function()
            error("AgentLink must use WebRequest.custom only")
        end,
        put = function()
            error("AgentLink must use WebRequest.custom only")
        end,
    }
end

local function open(route)
    local out = {}
    for _, r in ipairs(web.reqs) do
        if not r.done and (route == nil or r.route == route) then
            out[#out + 1] = r
        end
    end
    return out
end

local function all(route)
    local out = {}
    for _, r in ipairs(web.reqs) do
        if route == nil or r.route == route then
            out[#out + 1] = r
        end
    end
    return out
end

---The request trail, for assertion messages: "/pair+ /hello+ /poll" (+ = answered).
local function trail()
    local out = {}
    for _, r in ipairs(web.reqs) do
        out[#out + 1] = tostring(r.route) .. (r.done and "+" or "")
    end
    return table.concat(out, " ")
end

local function last(route)
    local l = open(route)
    return l[#l]
end

---Answer 200 to every open request on the post lane (and whatever each reply lets out), never a poll.
local function drain_posts()
    for _ = 1, 50 do
        local r = nil
        for _, x in ipairs(web.reqs) do
            if not x.done and x.route ~= "/poll" then
                r = x
            end
        end
        if not r then
            return
        end
        r.done = true
        r.cb({ is_done = true, is_error = false, response_code = 200, text = '{"ok":true}' })
    end
end

---TTS's callback: one request object. code 0 = a network failure (is_error, no response code).
local function reply(r, code, body)
    assert(r, "no such request")
    assert(not r.done, "a request is answered once")
    r.done = true
    local text = type(body) == "table" and AgentView.json(body) or body
    r.cb({
        is_done = true,
        is_error = code == 0 or code >= 400,
        response_code = code,
        text = text or "",
        error = code == 0 and "Cannot connect to destination host" or nil,
    })
end

local function tick(n)
    local w = nil
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        w = Bot.tick()
    end
    return w
end

---Blue's REAL action menu, raised by the engine (Red's Raider far away).
local function blue_menu()
    card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
    State.players.player1.hand = { SECRET_HAND }
    State.players.player1.deck = { SECRET_DECK }
    local u = State.units.T
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.active_player = "player2"
    State.initiative = "player2"
    Engagement.update()
    local res = Actions.begin_activation("T")
    assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
    Phases._prompt_action()
    local d = State.pending_decision
    assert(d and d.type == "action_choose_action" and d.player_key == "player2", "fixture: Blue's menu")
    return d, u
end

---The menu path: Hard -> the panel -> the code -> Pair -> /pair 200 -> /hello 200. The loop parked: ticks by hand.
local function pair_from_menu()
    stub(Setup, "start_standard", function() end)
    _G.setupVsAgent({ color = "Red" })
    _G.onAgentCodeChanged(nil, "123456")
    _G.onAgentPair(nil)
    reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
    reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false })
    Bot.stop()
    State.set_bot_driving(true)
end

local function scan(v, needle, depth)
    depth = depth or 0
    if type(v) == "string" then
        return v:find(needle, 1, true) ~= nil
    end
    if type(v) ~= "table" or depth > 6 then
        return false
    end
    for k, x in pairs(v) do
        if scan(k, needle, depth + 1) or scan(x, needle, depth + 1) then
            return true
        end
    end
    return false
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
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    Bot._remote_reset()
    Bot._levels = {}
    Bot.vs_bot = false
    State.bot_players = {}
    State.remote_players = {}
    install_web()
    AgentLink.reset()
    AgentLink._parked = {}
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    attrs = {}
    stub(_G.UI, "setAttribute", function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end)
end)

after_each(function()
    AgentLink.reset()
    AgentLink._parked = {}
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
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
-- J. The reply decoder
-- =========================================================================

describe("S156 J -- the reply decoder", function()
    it("J1. decodes objects, arrays, strings with escapes, numbers and words", function()
        local v = AgentLink.decode(
            '{"kind":"answer","id":12,"gen":3,"code":"2","value":{"action":"move","destination":[1.5,-2e1]},'
                .. '"s":"a\\"b\\\\c\\u00e9\\n","t":true,"f":false,"n":null,"e":[]}'
        )
        assert.are.equal("answer", v.kind)
        assert.are.equal(12, v.id)
        assert.are.equal("2", v.code)
        assert.are.same({ action = "move", destination = { 1.5, -20 } }, v.value)
        assert.are.equal('a"b\\c\195\169\n', v.s)
        assert.is_true(v.t)
        assert.is_false(v.f)
        assert.is_nil(v.n)
        assert.are.same({}, v.e)
    end)

    it("J2. anything that is not exactly one JSON value is nil, and it never throws", function()
        for _, bad in ipairs({
            "",
            "{",
            '{"a":1',
            '{"a":1}x',
            "[1,2",
            '{"a":}',
            "{'a':1}",
            '"unterminated',
            '"\\q"',
            "01x",
            "nan",
            string.rep("[", 30) .. string.rep("]", 30),
            false,
            42,
        }) do
            local ok, v = pcall(AgentLink.decode, bad)
            assert.is_true(ok, tostring(bad))
            assert.is_nil(v, tostring(bad))
        end
        assert.is_nil(AgentLink.decode(string.rep(" ", AgentLink.MAX_REPLY + 1)))
    end)

    it("J3. the encoder's own text reads back (the bodies the spec inspects)", function()
        local t = { game_id = "g1", id = 4, ok = false, options = { { code = "1", label = 'say "hi"' } } }
        assert.are.same(t, AgentLink.decode(AgentView.json(t)))
    end)
end)

-- =========================================================================
-- P. Pairing
-- =========================================================================

describe("S156 P -- pairing", function()
    it("P1. no request reaches the bridge before Pair except the code request; the field keeps digits only", function()
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal("true", attrs["engineAgentPanel.active"])
        assert.are.equal(AgentLink.PANEL_LINE, attrs["engineAgentPanelText.text"])
        -- the panel asks the bridge for a fresh code in the agent's chat: no token, no code in it
        local pr = all()
        assert.are.equal(1, #pr)
        assert.are.equal("/pair_request", pr[1].route)
        assert.is_nil(pr[1].headers.Authorization)
        assert.is_nil(pr[1].body.code)
        _G.onAgentCodeChanged(nil, "12a3-45 678")
        assert.are.equal("123456", AgentLink.typed)
        _G.onAgentCodeChanged(nil, "12 3")
        assert.are.equal("123", AgentLink.typed)
        -- catches: a short code sent
        _G.onAgentPair(nil)
        assert.are.equal(1, #all())
        assert.truthy(attrs["engineAgentPanelReason.text"]:find("6-digit", 1, true))
        assert.are.equal("unpaired", AgentLink.state)
        -- 1000 pumps and parked timers: still nothing
        for _ = 1, 1000 do
            AgentLink.pump()
        end
        AgentLink.run_parked()
        assert.are.equal(1, #all())
    end)

    it("P2. Pair posts the six digits to 127.0.0.1 as JSON, with no token", function()
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        local r = last("/pair")
        assert.is_table(r)
        assert.are.equal("http://127.0.0.1:8766/pair", r.url)
        assert.are.equal("POST", r.method)
        assert.are.equal("application/json", r.headers["Content-Type"])
        assert.is_nil(r.headers.Authorization)
        assert.are.equal("654321", r.body.code)
        -- (amended, S178 round 8, M-E: the protocol is 2 since the answers carry their numbers)
        assert.are.equal(AgentLink.PROTOCOL, r.body.protocol)
        assert.are.equal(2, AgentLink.PROTOCOL)
        assert.are.equal("pairing", AgentLink.state)
        -- a second Pair while one is in flight sends nothing
        _G.onAgentPair(nil)
        assert.are.equal(1, #all("/pair"))
    end)

    it("P3. a wrong code, a lock, an expired code and no bridge each say so in the panel", function()
        _G.setupVsAgent({ color = "Red" })
        local cases = {
            { 403, { error = "wrong code", tries_left = 4 }, "wrong code, 4 tries left" },
            { 403, { error = "wrong code", tries_left = 1 }, "wrong code, 1 try left" },
            { 423, { error = "locked" }, "locked" },
            { 410, { error = "expired" }, "expired" },
            { 0, nil, "no agent bridge" },
            { 200, "not json", "refused" },
        }
        for _, c in ipairs(cases) do
            _G.onAgentCodeChanged(nil, "111111")
            _G.onAgentPair(nil)
            reply(last("/pair"), c[1], c[2])
            assert.are.equal("unpaired", AgentLink.state)
            assert.truthy(
                tostring(attrs["engineAgentPanelReason.text"]):find(c[3], 1, true),
                tostring(attrs["engineAgentPanelReason.text"])
            )
            assert.is_false(AgentLink.paired())
        end
        -- nothing was armed, nothing was polled
        assert.is_false(State.is_remote("player2"))
        assert.are.equal(0, #all("/poll"))
        assert.are.equal(0, #all("/hello"))
    end)

    it("P4. paired from the menu: Normal's start, Blue remote, hello with the token, then the poll", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN })
        assert.is_true(State.is_remote("player2"))
        assert.is_true(Bot.vs_bot)
        assert.are.equal("hard", Bot.level("player2"))
        assert.are.equal("false", attrs["engineAgentPanel.active"])
        local h = last("/hello")
        assert.is_table(h)
        assert.are.equal("Bearer " .. TOKEN, h.headers.Authorization)
        assert.are.equal("player2", h.body.seat)
        assert.truthy(tostring(h.body.game_id):match("^g%x+$"))
        assert.are.equal(AgentLink.game_id, h.body.game_id)
        -- catches: the poll (or the sink) before the hello came back
        assert.are.equal(0, #all("/poll"))
        assert.is_nil(Bot.remote_sink)
        reply(h, 200, { ok = true, agent = "connected" })
        assert.are.equal(AgentLink.sink, Bot.remote_sink)
        assert.are.equal(1, #open("/poll"))
        assert.are.equal("Bearer " .. TOKEN, last("/poll").headers.Authorization)
        local paired_line, bot_line = false, false
        for _, s in ipairs(said) do
            paired_line = paired_line or s:find("[Agent] paired: the agent plays Blue, you play Red.", 1, true) ~= nil
            bot_line = bot_line or s:find("the bot plays Blue", 1, true) ~= nil
        end
        assert.is_true(paired_line)
        -- fix round: the bot's own start line (it says the bot plays Blue) is not printed for an agent start
        assert.is_false(bot_line, table.concat(said, " | "))
        -- the token is nowhere on the module, in State or in any attribute painted
        assert.is_false(scan(AgentLink, TOKEN))
        assert.is_false(scan(State, TOKEN))
        assert.is_false(scan(attrs, TOKEN))
        assert.is_false(scan(said, TOKEN))
    end)
end)

-- =========================================================================
-- T. The transport
-- =========================================================================

describe("S156 T -- the transport", function()
    it("T1. one poll in flight over 39 pumps and 100 ticks; the next poll only from the callback", function()
        pair_from_menu()
        blue_menu()
        -- (fix round: past AgentLink.STALL_PUMPS a poll with no callback is given up: T5)
        for i = 1, 100 do
            tick()
            if i < AgentLink.STALL_PUMPS then
                AgentLink.pump()
            end
        end
        AgentLink.run_parked()
        assert.are.equal(1, #open("/poll"))
        assert.are.equal(1, #all("/poll"))
        -- a stray second caller (a timer, a re-hello) while one is in flight sends nothing
        for _ = 1, 10 do
            AgentLink._poll()
        end
        assert.are.equal(1, #all("/poll"))
        -- an idle reply: the agent's last call is read, and exactly one new poll goes out
        reply(last("/poll"), 200, { kind = "idle", agent_seen_s = 7 })
        assert.are.equal(7, AgentLink.agent_seen_s)
        assert.are.equal(1, #open("/poll"))
        assert.are.equal(2, #all("/poll"))
    end)

    it("T2. a non-200 or malformed reply is no answer, never throws, and the poll backs off", function()
        pair_from_menu()
        local d = blue_menu()
        tick()
        for _, c in ipairs({ { 500, "oops" }, { 200, "{broken" }, { 0, nil }, { 409, { error = "x" } } }) do
            local p = last("/poll")
            assert.has_no.errors(function()
                reply(p, c[1], c[2])
            end)
            assert.are.equal(d, State.pending_decision, "nothing was delivered")
            -- the retry waits for its back-off timer: none in flight meanwhile
            assert.are.equal(0, #open("/poll"))
            AgentLink.run_parked()
            assert.are.equal(1, #open("/poll"))
        end
        assert.are.equal("lost", AgentLink.state, "three failures in a row read as lost")
        reply(last("/poll"), 200, { kind = "idle" })
        assert.are.equal("paired", AgentLink.state)
    end)

    it("T3. a 401 drops the token and the sink; the panel asks for a new code", function()
        pair_from_menu()
        blue_menu()
        tick()
        reply(last("/poll"), 401, { error = "missing or wrong token" })
        assert.is_false(AgentLink.paired())
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_nil(Bot.remote_sink)
        assert.is_true(State.is_remote("player2"), "the seat still waits for the agent")
        local n = #web.reqs
        AgentLink.run_parked()
        for _ = 1, 50 do
            tick()
            AgentLink.pump()
        end
        AgentLink.run_parked()
        assert.are.equal(n, #web.reqs, "nothing is sent without a token: " .. trail())
        -- the decision posted before the 401 comes back late: its generation is gone, nothing follows
        reply(last("/decision"), 200, { ok = true })
        assert.are.equal(n, #web.reqs, trail())
    end)

    it("T4. the post lane: one in flight, in order; a newer decision replaces one not yet sent", function()
        pair_from_menu()
        AgentLink._post("/delivered", { game_id = AgentLink.game_id, id = 1, ok = true })
        AgentLink._post("/decision", { game_id = AgentLink.game_id, id = 2 }, "decision")
        AgentLink._post("/decision", { game_id = AgentLink.game_id, id = 3 }, "decision")
        assert.are.equal(1, #open("/delivered"))
        assert.are.equal(0, #open("/decision"))
        reply(last("/delivered"), 200, { ok = true })
        local d = open("/decision")
        assert.are.equal(1, #d)
        assert.are.equal(3, d[1].body.id)
        -- a network failure retries the same body after the back-off
        reply(d[1], 0, nil)
        assert.are.equal(0, #open("/decision"))
        AgentLink.run_parked()
        assert.are.equal(3, last("/decision").body.id)
        reply(last("/decision"), 200, { ok = true })
        assert.are.equal(0, #AgentLink.queue)
    end)
end)

-- =========================================================================
-- D. Decisions through the engine
-- =========================================================================

describe("S156 D -- a decision, its answer and a query, through the real engine", function()
    it("D1. the body: the engine's id and codes, the view, the token; no card of Red's hand or deck", function()
        pair_from_menu()
        blue_menu()
        tick()
        local r = last("/decision")
        assert.is_table(r, "the sink posted the decision")
        local st = Bot.remote_status()
        local b = r.body
        assert.are.equal("decision", b.status)
        assert.are.equal(st.id, b.id)
        assert.are.equal(st.gen, b.gen)
        assert.are.equal(AgentLink.game_id, b.game_id)
        assert.are.equal("action_choose_action", b.type)
        assert.is_true(#b.options > 0)
        for k, o in ipairs(b.options) do
            assert.are.equal(tostring(k), o.code)
        end
        assert.is_table(b.view)
        assert.are.equal("Bearer " .. TOKEN, r.headers.Authorization)
        assert.is_nil(r.data:find(SECRET_HAND, 1, true), "Red's hand")
        assert.is_nil(r.data:find(SECRET_DECK, 1, true), "Red's deck")
        assert.is_nil(b.context and type(b.context) == "table" and b.context.hand)
        -- one decision, one post, however many ticks
        tick(20)
        assert.are.equal(1, #all("/decision"))
    end)

    it("D2. an answer by code is delivered once through Bot.remote_answer and acknowledged", function()
        pair_from_menu()
        local d = blue_menu()
        tick()
        local b = last("/decision").body
        reply(last("/decision"), 200, { ok = true })
        local end_code = nil
        for _, o in ipairs(b.options) do
            if o.kind == "end" then
                end_code = o.code
            end
        end
        assert.is_string(end_code, "the menu lists end")
        local calls = {}
        local real = Bot.remote_answer
        stub(Bot, "remote_answer", function(id, gen, ans)
            calls[#calls + 1] = { id, gen, ans }
            return real(id, gen, ans)
        end)
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = end_code })
        assert.are.equal(1, #calls)
        assert.are.same({ b.id, b.gen, { code = end_code } }, calls[1])
        assert.are_not.equal(d, State.pending_decision, "the menu was answered")
        local ack = last("/delivered")
        assert.is_table(ack)
        assert.is_true(ack.body.ok)
        assert.are.equal(b.id, ack.body.id)
        assert.are.equal(1, #open("/poll"), "polling again")
    end)

    it("D3. a stale generation is dropped: nothing resolves, the ack says why", function()
        pair_from_menu()
        local d = blue_menu()
        tick()
        local b = last("/decision").body
        reply(last("/decision"), 200, { ok = true })
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen - 1, code = "1" })
        assert.are.equal(d, State.pending_decision)
        -- the engine re-sends the current decision (marked stale_answer) on the post lane, then the ack follows
        local again = last("/decision")
        assert.is_table(again, trail())
        assert.are.equal(b.id, again.body.id)
        reply(again, 200, { ok = true })
        local ack = last("/delivered")
        assert.is_table(ack, trail())
        assert.is_false(ack.body.ok)
        assert.is_string(ack.body.reason)
        -- garbage answers never throw and never deliver
        for _, junk in ipairs({
            { kind = "answer", id = b.id, gen = b.gen, code = "1; os.exit()" },
            { kind = "answer", id = b.id, gen = b.gen, value = { target_id = "<script>" } },
            { kind = "answer", id = b.id, gen = b.gen },
            { kind = "answer", gen = b.gen, code = "1" },
            { kind = "nonsense" },
        }) do
            drain_posts()
            assert.has_no.errors(function()
                reply(last("/poll"), 200, junk)
            end)
            assert.are.equal(d, State.pending_decision)
        end
    end)

    it("D4. an answer by value goes through AgentView.decode_value, then Bot.remote_answer", function()
        pair_from_menu()
        local d = blue_menu()
        tick()
        local b = last("/decision").body
        reply(last("/decision"), 200, { ok = true })
        local decoded = {}
        local real = AgentView.decode_value
        stub(AgentView, "decode_value", function(v)
            decoded[#decoded + 1] = v
            return real(v)
        end)
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, value = "end" })
        assert.are.same({ "end" }, decoded)
        local ack = last("/delivered")
        if ack.body.ok then
            assert.are_not.equal(d, State.pending_decision)
        else
            -- the menu may be code-only (a row with its own delivery): refused with the engine's reason
            assert.truthy(tostring(ack.body.reason):find("code", 1, true), tostring(ack.body.reason))
        end
        -- the agent's codes are read back to unit ids before the engine sees them (E1 is Red's Raider "R")
        local got = {}
        stub(Bot, "remote_answer", function(_id, _gen, ans)
            got[#got + 1] = ans
            return false, "spy"
        end)
        drain_posts()
        local cur = Bot.remote_status()
        reply(
            last("/poll"),
            200,
            { kind = "answer", id = cur.id, gen = cur.gen, value = { action = "attack", target_id = "E1" } }
        )
        assert.are.equal(1, #got)
        assert.are.equal("R", got[1].value.target_id)
    end)

    it("D5. a query is answered by AgentView.query for Blue, its memos reset, the result posted", function()
        pair_from_menu()
        blue_menu()
        tick()
        reply(last("/decision"), 200, { ok = true })
        local seen = {}
        local real = AgentView.query
        stub(AgentView, "query", function(req)
            seen[#seen + 1] = { op = req.op, me = AgentView.C.me, memo = type(AgentView._ext_memo) }
            return real(req)
        end)
        reply(last("/poll"), 200, { kind = "query", qid = 7, req = { op = "reach", unit = "M1" } })
        assert.are.same({ { op = "reach", me = "player2", memo = "table" } }, seen)
        assert.is_nil(AgentView._ext_memo)
        local res = last("/query_result")
        assert.is_table(res)
        assert.are.equal(7, res.body.qid)
        assert.is_table(res.body.result)
        assert.is_nil(res.data:find(SECRET_HAND, 1, true))
        -- an op outside the list is never run
        reply(res, 200, { ok = true })
        reply(last("/poll"), 200, { kind = "query", qid = 8, req = { op = "debug_dump" } })
        assert.are.equal(1, #seen)
        assert.are.equal("unknown query", last("/query_result").body.result.error)
        -- a fault's own text never goes out
        stub(AgentView, "query", function()
            error("secret engine detail " .. SECRET_HAND)
        end)
        reply(last("/query_result"), 200, { ok = true })
        reply(last("/poll"), 200, { kind = "query", qid = 9, req = { op = "view" } })
        local r9 = last("/query_result")
        assert.are.equal("the query failed", r9.body.result.error)
        assert.is_nil(r9.data:find(SECRET_HAND, 1, true))
    end)
end)

-- =========================================================================
-- S. The thinking line and the 90 s popup
-- =========================================================================

describe("S156 S -- the thinking line and the stuck popup", function()
    local function wait_s(s)
        tick(math.floor(s / Bot.TICK_SECONDS))
        AgentLink.pump()
    end

    it("S1. the thinking line counts, and reads 'no answer' after 90 s", function()
        pair_from_menu()
        blue_menu()
        tick()
        wait_s(42)
        assert.are.equal("Blue (Agent) is thinking... 0:42", AgentLink.thinking_text("player2"))
        assert.are.equal("Blue (Agent) is thinking... 0:42", UI_Decision.bot_thinking_text("player2"))
        assert.are.equal("Blue (Agent) is thinking... 0:42", attrs["enginePromptText.text"])
        wait_s(48)
        assert.are.equal("Blue (Agent): no answer for 1:30", AgentLink.thinking_text("player2"))
        assert.is_nil(AgentLink.thinking_text("player1"), "a human seat keeps ui.lua's own line")
    end)

    it("S2. the popup shows at 90 s, not before; Keep waiting re-offers it 90 s later", function()
        pair_from_menu()
        blue_menu()
        tick()
        wait_s(89)
        assert.are_not.equal("true", attrs["engineAgentStuck.active"])
        wait_s(1)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        local text = attrs["engineAgentStuckText.text"]
        assert.truthy(text:find("It seems the agent got stuck (no answer for 1:30).", 1, true), text)
        assert.truthy(text:find("Switch Blue to Normal", 1, true))
        assert.truthy(text:find("agent's chat", 1, true))
        _G.onAgentStuckWait(nil)
        assert.are.equal("false", attrs["engineAgentStuck.active"])
        wait_s(89)
        assert.are.equal("false", attrs["engineAgentStuck.active"])
        wait_s(1)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        -- the agent gone (the bridge's agent_seen_s): the first sentence says so
        AgentLink.agent_seen_s = 130
        AgentLink.pump()
        assert.truthy(attrs["engineAgentStuckText.text"]:find("The agent has not called for 2:10.", 1, true))
        -- nothing was answered for the agent, ever
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.are.equal(0, Bot.remote_status().answers)
    end)

    it("S3. an answer arriving while it is open closes it", function()
        pair_from_menu()
        blue_menu()
        tick()
        local b = last("/decision").body
        reply(last("/decision"), 200, { ok = true })
        wait_s(90)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        local end_code = nil
        for _, o in ipairs(b.options) do
            if o.kind == "end" then
                end_code = o.code
            end
        end
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = end_code })
        assert.are.equal("false", attrs["engineAgentStuck.active"])
    end)

    it("S3b. the engine moving on to a new decision (not through the link) closes it too", function()
        pair_from_menu()
        blue_menu()
        tick()
        local b = last("/decision").body
        wait_s(90)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        local end_code = nil
        for _, o in ipairs(b.options) do
            if o.kind == "end" then
                end_code = o.code
            end
        end
        -- the engine raises a NEW Blue menu (another table: a new item, a new id) and a few ticks pass before the
        -- pump runs, so the new item has waited a little already
        assert.is_string(end_code)
        Phases._prompt_action()
        tick(4)
        assert.are_not.equal(b.id, Bot.remote_status().id)
        assert.is_true(Bot.remote_wait_s() > 0)
        AgentLink.pump()
        assert.are.equal("false", attrs["engineAgentStuck.active"])
    end)

    it(
        "S4. Switch to Normal: one take-over, one /bye, the poll stops, the chat line; a late answer is dropped",
        function()
            pair_from_menu()
            local d = blue_menu()
            tick()
            local b = last("/decision").body
            reply(last("/decision"), 200, { ok = true })
            wait_s(90)
            local takes = 0
            local real = Bot.remote_take_over
            stub(Bot, "remote_take_over", function(pk)
                takes = takes + 1
                return real(pk)
            end)
            _G.onAgentStuckSwitch(nil)
            assert.are.equal(1, takes)
            assert.is_false(State.is_remote("player2"))
            assert.is_true(State.is_bot("player2"))
            assert.are.equal("hard", Bot.level("player2"))
            assert.are.equal("false", attrs["engineAgentStuck.active"])
            local line = false
            for _, s in ipairs(said) do
                line = line or s == "[Agent] Blue is now played by the bot (Normal) for the rest of the game."
            end
            assert.is_true(line)
            local bye = last("/bye")
            assert.is_table(bye)
            assert.are.equal("switched", bye.body.reason)
            assert.are.equal(90, bye.body.waited_s)
            -- the open poll comes back with a late answer: dropped (the generation moved), and no new poll
            reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = "1" })
            assert.are.equal(d, State.pending_decision)
            reply(bye, 200, { ok = true })
            -- (owner, 2026-12-28: one pairing per session) the game's link is gone, the token is kept
            assert.are.equal("paired", AgentLink.state)
            assert.is_nil(AgentLink.game_id)
            assert.is_false(AgentLink.hello_done)
            assert.are.equal(0, #open("/poll"))
            _G.onAgentStuckSwitch(nil)
            assert.are.equal(1, #all("/bye"), "a second press sends nothing")
            -- the bot answers the waiting menu now
            tick(3)
            assert.are_not.equal(d, State.pending_decision)
        end
    )

    it("S5. the HUD Blue toggle on an agent seat opens the confirm; it never switches by itself", function()
        pair_from_menu()
        blue_menu()
        tick()
        onBotSeatToggle()
        assert.is_true(State.is_remote("player2"), "no silent take-over")
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        assert.truthy(attrs["engineAgentStuckText.text"]:find("Switch Blue to Normal", 1, true))
        _G.onAgentStuckWait(nil)
        assert.is_true(State.is_remote("player2"))
        onBotSeatToggle()
        _G.onAgentStuckSwitch(nil)
        assert.is_false(State.is_remote("player2"))
        assert.is_true(State.is_bot("player2"))
    end)
end)

describe("S156 S6 -- the end of the game", function()
    it("S6. game over: one /bye 'over' with the result, the poll stops", function()
        pair_from_menu()
        State.players.player1.mastery = 50
        State.players.player2.mastery = 31
        State.game_result = { winner = "player1", reason = "mastery" }
        AgentLink.pump()
        AgentLink.pump()
        local byes = all("/bye")
        assert.are.equal(1, #byes)
        assert.are.equal("over", byes[1].body.reason)
        assert.are.same(
            { winner = "player1", reason = "mastery", round = 2, mastery = { player1 = 50, player2 = 31 } },
            byes[1].body.result
        )
        reply(last("/poll"), 200, { kind = "idle" })
        assert.are.equal(0, #open("/poll"), "no poll after the end")
        State.game_result = nil
    end)
end)

-- =========================================================================
-- M. The menu, the level words, the toggle
-- =========================================================================

describe("S156 M -- menu, words and toggle", function()
    local function element(xml, id)
        local at = xml:find('id="' .. id .. '"', 1, true)
        assert.is_truthy(at, id)
        local s = xml:sub(1, at):match(".*()<")
        return xml:sub(s, xml:find(">", at, true))
    end

    it("M1. Easy -> setupVsBotEasy, Normal -> setupVsBotHard, Hard -> setupVsAgent; the agent panels exist", function()
        local xml = UI_Engine.get_xml()
        local easy = element(xml, "engineVsBotEasyBtn")
        local normal = element(xml, "engineVsBotMenuBtn")
        local hard = element(xml, "engineVsBotHardBtn")
        assert.truthy(easy:find('onClick="setupVsBotEasy"', 1, true))
        assert.truthy(easy:find('text="Easy"', 1, true))
        assert.truthy(normal:find('onClick="setupVsBotHard"', 1, true))
        assert.truthy(normal:find('text="Normal"', 1, true))
        assert.truthy(hard:find('onClick="setupVsAgent"', 1, true))
        assert.truthy(hard:find('text="Hard"', 1, true))
        for _, id in ipairs({
            "engineAgentPanel",
            "engineAgentCodeInput",
            "engineAgentPairBtn",
            "engineAgentCancelBtn",
            "engineAgentPanelText",
            "engineAgentPanelReason",
            "engineAgentStuck",
            "engineAgentStuckText",
            "engineAgentSwitchBtn",
            "engineAgentWaitBtn",
        }) do
            assert.truthy(element(xml, id), id)
        end
        assert.truthy(element(xml, "engineAgentCodeInput"):find('onValueChanged="onAgentCodeChanged"', 1, true))
        assert.truthy(element(xml, "engineAgentPairBtn"):find('onClick="onAgentPair"', 1, true))
        assert.truthy(element(xml, "engineAgentCancelBtn"):find('onClick="onAgentCancel"', 1, true))
        assert.truthy(element(xml, "engineAgentSwitchBtn"):find('onClick="onAgentStuckSwitch"', 1, true))
        assert.truthy(element(xml, "engineAgentWaitBtn"):find('onClick="onAgentStuckWait"', 1, true))
        for _, fn in ipairs({
            "setupVsAgent",
            "onAgentCodeChanged",
            "onAgentPair",
            "onAgentCancel",
            "onAgentStuckSwitch",
            "onAgentStuckWait",
        }) do
            assert.is_function(_G[fn], fn)
        end
        assert.is_nil(UI_Engine.ABOUT_TEXT:find("Easy, Normal and Hard buttons start a game against a bot", 1, true))
        -- S279 (naming): Hard is Claude through the connector
        assert.truthy(UI_Engine.ABOUT_TEXT:find("Hard pairs Claude, which plays Blue through the connector", 1, true))
        assert.is_nil(UI_Engine.ABOUT_TEXT:find("chat agent", 1, true))
        assert.truthy(UI_Engine.get_xml():find('text="Hard: Claude plays Blue"', 1, true))
    end)

    it("M2. the words: easy reads Easy, hard reads Normal; the toggle names the agent seat", function()
        Bot.set_level("player2", "hard")
        assert.are.equal("Normal", Bot.level_word("player2"))
        Bot.set_level("player2", "easy")
        assert.are.equal("Easy", Bot.level_word("player2"))
        State.bot_players = { player2 = true }
        Bot.set_level("player2", "hard")
        assert.are.equal("Blue: Bot (Normal)", UI_Engine.bot_toggle_label())
        assert.are.equal("Blue (Bot, Normal) is thinking...", UI_Decision.bot_thinking_text("player2"))
        Bot.set_remote("player2", true)
        Bot.stop()
        assert.are.equal("Blue: Agent (Hard, not paired)", UI_Engine.bot_toggle_label())
        assert.are.equal("Blue (Agent): waiting for pairing", UI_Decision.bot_thinking_text("player2"))
        Bot.set_remote("player2", false)
        State.remote_players = {}
        pair_from_menu()
        assert.are.equal("Blue: Agent (Hard)", UI_Engine.bot_toggle_label())
    end)

    it("M3. setupVsBot (the old Normal global) now starts the bot the menu calls Normal: level hard", function()
        stub(Setup, "start_standard", function() end)
        setupVsBot({ color = "Red" })
        Bot.stop()
        assert.are.equal("hard", Bot.level("player2"))
        setupVsBotHard({ color = "Red" })
        Bot.stop()
        assert.are.equal("hard", Bot.level("player2"))
        setupVsBotEasy({ color = "Red" })
        Bot.stop()
        assert.are.equal("easy", Bot.level("player2"))
    end)

    it("M4. the toggle turns a human Blue into the bot at level hard (never the dropped level)", function()
        assert.are.equal("normal", Bot.level("player2"))
        onBotSeatToggle()
        Bot.stop()
        assert.is_true(State.is_bot("player2"))
        assert.are.equal("hard", Bot.level("player2"))
        assert.are.equal("Blue: Bot (Normal)", attrs["engineBotToggleBtn.text"])
        -- an Easy seat keeps Easy across the toggle
        onBotSeatToggle()
        Bot.set_level("player2", "easy")
        onBotSeatToggle()
        Bot.stop()
        assert.are.equal("easy", Bot.level("player2"))
    end)

    it("M5. a save made against the old Normal (no level stored) loads as hard, announced Normal", function()
        Bot.after_load({ vs_bot = true }, true)
        Bot.stop()
        assert.are.equal("hard", Bot.level("player2"))
        local line = false
        for _, s in ipairs(said) do
            line = line or s:find("Clash vs Bot game (Normal)", 1, true) ~= nil
        end
        assert.is_true(line)
        Bot.after_load({ vs_bot = true, bot_levels = { player2 = "easy" } }, true)
        Bot.stop()
        assert.are.equal("easy", Bot.level("player2"))
        -- a two-human save sets no level
        Bot.after_load({}, true)
        assert.are.equal("normal", Bot.level("player2"))
    end)
end)

-- =========================================================================
-- R. The save and a reload
-- =========================================================================

describe("S156 R -- the save and a reload", function()
    local store

    local function deep(v)
        if type(v) ~= "table" then
            return v
        end
        local out = {}
        for k, x in pairs(v) do
            out[k] = deep(x)
        end
        return out
    end

    before_each(function()
        store = {}
        local n = 0
        stub(JSON, "encode", function(v)
            n = n + 1
            local key = "S156JSON#" .. n
            store[key] = deep(v)
            return key
        end)
        stub(JSON, "decode", function(s)
            local v = store[s]
            return v ~= nil and deep(v) or nil
        end)
    end)

    it("R1. the save carries the seat and the game id, never the token", function()
        pair_from_menu()
        blue_menu()
        tick()
        local key = onSave()
        local data = store[key]
        assert.is_table(data)
        assert.is_table(data.bot_remote)
        assert.are.equal(AgentLink.game_id, data.bot_remote.game_id)
        assert.is_false(scan(data, TOKEN), "the token is never saved")
        assert.is_false(scan(data, "Bearer"), "nor any header")
    end)

    it("R2. a reload: unpaired, the panel, nothing sent before the code; then hello with the same game id", function()
        pair_from_menu()
        blue_menu()
        tick()
        local gid = AgentLink.game_id
        local gen0 = Bot.remote_status().gen
        local saved_fields = Bot.save_fields()
        -- the reload: a fresh link, the loop re-armed by Bot.after_load
        web.reqs = {}
        Bot.after_load({ vs_bot = true, bot_levels = { player2 = "hard" }, bot_remote = saved_fields.bot_remote }, true)
        Bot.stop()
        State.set_bot_driving(true)
        assert.is_true(State.is_remote("player2"))
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_false(AgentLink.paired())
        assert.are.equal(gid, AgentLink.game_id)
        assert.are.equal("true", attrs["engineAgentPanel.active"])
        assert.are.equal("Blue (Agent): waiting for pairing", AgentLink.thinking_text("player2"))
        -- the reloaded menu waits: ticks, pumps, timers -- only the code request
        Phases._prompt_action()
        tick(30)
        for _ = 1, 30 do
            AgentLink.pump()
        end
        AgentLink.run_parked()
        for _, r in ipairs(all()) do
            assert.are.equal("/pair_request", r.route, tostring(r.route))
            assert.is_nil(r.headers.Authorization)
        end
        -- the popup applies while unpaired too
        tick(math.floor(90 / Bot.TICK_SECONDS))
        AgentLink.pump()
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        assert.truthy(attrs["engineAgentStuckText.text"]:find("not paired", 1, true))
        -- pair again: hello with the saved game id, then the waiting decision is re-sent (new generation)
        _G.onAgentStuckWait(nil)
        _G.onAgentCodeChanged(nil, "222333")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN .. "2" })
        local h = last("/hello")
        assert.are.equal(gid, h.body.game_id)
        assert.are.equal("Bearer " .. TOKEN .. "2", h.headers.Authorization)
        reply(h, 200, { ok = true, agent = "connected", resumed = true })
        tick()
        local dec = last("/decision")
        assert.is_table(dec, "the waiting decision is sent after pairing")
        assert.is_true(dec.body.gen > gen0)
        assert.are.equal(gid, dec.body.game_id)
    end)

    it(
        "R4. the pump's own timer outlives a wrong code: the popup still comes, with no pump call by the spec",
        function()
            pair_from_menu()
            blue_menu()
            tick()
            local saved_fields = Bot.save_fields()
            Bot.after_load(
                { vs_bot = true, bot_levels = { player2 = "hard" }, bot_remote = saved_fields.bot_remote },
                true
            )
            Bot.stop()
            State.set_bot_driving(true)
            Phases._prompt_action()
            _G.onAgentCodeChanged(nil, "999999")
            _G.onAgentPair(nil)
            reply(last("/pair"), 403, { error = "wrong code", tries_left = 4 })
            -- the first tick hands the re-raised menu over (wait 0); 180 more make 90 s
            tick(1 + math.floor(90 / Bot.TICK_SECONDS))
            assert.are.equal(90, Bot.remote_wait_s())
            attrs["engineAgentStuck.active"] = nil
            for _ = 1, 3 do
                AgentLink.run_parked()
            end
            assert.are.equal("true", attrs["engineAgentStuck.active"])
        end
    )

    it("R3. a load that is not an agent game drops a live link (an in-VM reload keeps no token)", function()
        pair_from_menu()
        assert.is_true(AgentLink.paired())
        Bot.after_load({ vs_bot = true, bot_levels = { player2 = "easy" } }, true)
        Bot.stop()
        assert.is_false(AgentLink.paired())
        assert.are.equal("off", AgentLink.state)
        -- the old poll's late reply does nothing
        local p = last("/poll")
        if p then
            reply(p, 200, { kind = "answer", id = 1, gen = 1, code = "1" })
        end
        assert.are.equal(0, #all("/delivered"))
    end)
end)

-- =========================================================================
-- F. The S-D fix round (docs/progress/phase_4f.md section 7): one example per finding
-- =========================================================================

describe("S156 F -- the fix round", function()
    local function wait_s(s)
        tick(math.floor(s / Bot.TICK_SECONDS))
        AgentLink.pump()
    end

    local function said_has(needle)
        for _, s in ipairs(said) do
            if s:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---Blue's placement turn (a decision-free item) with a row that carries nothing (the carry "in flight").
    local function blue_placement()
        stub(Placement, "drops_open", function()
            return true
        end)
        State.placement = { stage = "terrain_1", turn = 2 }
        Bot.set_remote_options(function()
            return { { label = "skip terrain", deliver = function() end } }
        end)
    end

    local function end_code(b)
        for _, o in ipairs(b.options) do
            if o.kind == "end" then
                return o.code
            end
        end
        return nil
    end

    it("FM1. an answered decision-free item counts no wait: the popup does not come back", function()
        pair_from_menu()
        blue_placement()
        tick()
        local b = last("/decision")
        assert.is_table(b, "the placement was posted: " .. trail())
        assert.truthy(tostring(b.body.type):find("placement", 1, true), tostring(b.body.type))
        reply(b, 200, { ok = true })
        wait_s(95)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        reply(last("/poll"), 200, { kind = "answer", id = b.body.id, gen = b.body.gen, code = "1" })
        assert.is_true(last("/delivered").body.ok, "delivered")
        assert.are.equal("false", attrs["engineAgentStuck.active"])
        -- the carry is in flight: the same item, the clock frozen at 95 s
        for _ = 1, 5 do
            AgentLink.pump()
        end
        -- catches: the popup reopened at once (the frozen 95 s read as a wait)
        assert.are.equal("false", attrs["engineAgentStuck.active"])
        assert.are.equal("Blue (Agent) is thinking... 0:00", AgentLink.thinking_text("player2"))
    end)

    it("FM1b. the thinking line counts on a decision-free step too", function()
        pair_from_menu()
        blue_placement()
        tick()
        wait_s(12)
        assert.is_nil(State.pending_decision)
        assert.are.equal("Blue (Agent) is thinking... 0:12", attrs["enginePromptText.text"])
    end)

    it("FM2. Cancel stops a /pair in flight: its late 200 starts nothing; Hard works again", function()
        local starts = 0
        stub(Setup, "start_standard", function()
            starts = starts + 1
        end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        assert.are.equal("pairing", AgentLink.state)
        _G.onAgentCancel(nil)
        assert.are.equal("off", AgentLink.state)
        reply(last("/pair"), 200, { ok = true, token = TOKEN })
        assert.are.equal(0, starts)
        assert.is_false(State.is_remote("player2"))
        assert.are.equal(0, #all("/hello"))
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal("unpaired", AgentLink.state)
        assert.are.equal("true", attrs["engineAgentPanel.active"])
    end)

    it("FM3. another menu start while the panel is open cancels the agent start; one start only", function()
        local starts = 0
        stub(Setup, "start_standard", function()
            starts = starts + 1
            State._game_epoch = State._game_epoch + 1
        end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        setupVsBotEasy({ color = "Red" })
        Bot.stop()
        assert.are.equal(1, starts)
        assert.are.equal("off", AgentLink.state)
        assert.are.equal("false", attrs["engineAgentPanel.active"])
        reply(last("/pair"), 200, { ok = true, token = TOKEN })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        assert.are.equal(1, starts, "the late pairing and a second Pair start nothing")
        assert.are.equal(1, #all("/pair"), "a cancelled start sends no second /pair")
        assert.are.equal("easy", Bot.level("player2"))
        assert.is_false(State.is_remote("player2"))
    end)

    it("FM3b. a start the link was not told of (the epoch moved) is refused at pairing", function()
        local starts = 0
        stub(Setup, "start_standard", function()
            starts = starts + 1
        end)
        _G.setupVsAgent({ color = "Red" })
        State._game_epoch = State._game_epoch + 1
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN })
        assert.are.equal(0, starts)
        assert.are.equal("off", AgentLink.state)
        assert.is_true(said_has("another game was started"))
    end)

    it("FM3c. the agent start switches the engine on; the engine switch cancels a pending start", function()
        local enabled = {}
        stub(_G, "EngineMode", {
            enabled = false,
            set_enabled = function(on)
                _G.EngineMode.enabled = on
                enabled[#enabled + 1] = on
            end,
            refresh_ui = function() end,
        })
        pair_from_menu()
        assert.are.same({ true }, enabled)
        AgentLink.reset()
        Bot._remote_disarm("player2")
        State.current_phase = "setup"
        State.setup_started = false
        _G.setupVsAgent({ color = "Red" })
        _G.onEngineSwitchToggle(nil)
        assert.are.equal("off", AgentLink.state)
        assert.are.equal("false", attrs["engineAgentPanel.active"])
    end)

    it("FM4. after the end's /bye the game's link is gone and Hard starts a second game on the kept token", function()
        pair_from_menu()
        local g1 = AgentLink.game_id
        State.game_result = { winner = "player1", reason = "mastery" }
        AgentLink.pump()
        reply(last("/bye"), 200, { ok = true })
        State.game_result = nil
        -- (owner, 2026-12-28: one pairing per session) no game, no hello, the token kept
        assert.are.equal("paired", AgentLink.state)
        assert.is_nil(AgentLink.game_id)
        assert.is_false(AgentLink.hello_done)
        local pairs_before = #all("/pair")
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal(pairs_before, #all("/pair"), "no code asked for")
        local h = last("/hello")
        assert.is_table(h)
        assert.are_not.equal(g1, h.body.game_id)
    end)

    it("FM4c. a link that is still in a game is never reused: the menu's Hard pairs afresh", function()
        pair_from_menu()
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal("unpaired", AgentLink.state)
        assert.are.equal("true", attrs["engineAgentPanel.active"])
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        assert.is_table(last("/pair"))
    end)

    it(
        "FM4d. reuse_start refuses a paired link that still names a game, even with no hello done or in flight",
        function()
            pair_from_menu()
            local g1 = AgentLink.game_id
            assert.is_string(g1)
            -- only the game-id term holds the gate shut: paired, no hello done, none in flight
            AgentLink.hello_done = false
            AgentLink.hello_busy = false
            assert.is_true(AgentLink.paired())
            local hellos = #all("/hello")
            assert.is_false(AgentLink.reuse_start("Red"))
            assert.are.equal(hellos, #all("/hello"), "no hello sent on the old game's link")
            assert.are.equal(g1, AgentLink.game_id)
            assert.is_falsy(AgentLink._reused)
        end
    )

    it("FM4b. a /bye a dead bridge never answers is given up: the link is off", function()
        pair_from_menu()
        State.game_result = { winner = "player1", reason = "mastery" }
        AgentLink.pump()
        for _ = 1, AgentLink.BYE_TRIES do
            local b = last("/bye")
            assert.is_table(b, trail())
            reply(b, 0, nil)
            AgentLink.run_parked()
        end
        State.game_result = nil
        assert.are.equal("off", AgentLink.state)
        assert.is_nil(last("/bye"), "no retry after the cap")
    end)

    it("FM4c. Hard on a link left paired (no bye) disarms it first", function()
        pair_from_menu()
        assert.are.equal("paired", AgentLink.state)
        local old_poll = last("/poll")
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_false(AgentLink.paired())
        -- the old link's generation is gone: its poll's late reply polls no more
        reply(old_poll, 200, { kind = "idle" })
        assert.are.equal(1, #all("/poll"), trail())
    end)

    it("FT7. a refusal (4xx) on the post lane still proves the bridge is there: lost reads paired", function()
        pair_from_menu()
        AgentLink.state = "lost"
        AgentLink._post("/delivered", { game_id = AgentLink.game_id, id = 1, ok = true })
        reply(last("/delivered"), 400, { error = "x" })
        assert.are.equal("paired", AgentLink.state)
    end)

    it("FT5d. the post lane's stall clock is per request too", function()
        pair_from_menu()
        for i = 1, 2 do
            AgentLink._post("/delivered", { game_id = AgentLink.game_id, id = i, ok = true })
            for _ = 1, AgentLink.STALL_PUMPS - 5 do
                AgentLink.pump()
            end
            reply(last("/delivered"), 200, { ok = true })
            reply(last("/poll"), 200, { kind = "idle" }) -- the poll lane answered in turn too
        end
        assert.are.equal(2, #all("/delivered"), trail())
    end)

    it("FM5. a poll reply 'bye' (the bridge stopped): no token, unpaired, the panel opens; Pair works", function()
        pair_from_menu()
        blue_menu()
        tick()
        reply(last("/poll"), 200, { kind = "bye", reason = "the bridge stopped" })
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_false(AgentLink.paired())
        assert.are.equal("true", attrs["engineAgentPanel.active"])
        assert.truthy(tostring(attrs["engineAgentPanelReason.text"]):find("stopped", 1, true))
        _G.onAgentCodeChanged(nil, "222333")
        _G.onAgentPair(nil)
        assert.is_table(last("/pair"))
    end)

    it("FM6. a /decision refused with a 4xx is sent again at the next tick; past the cap the link is lost", function()
        pair_from_menu()
        blue_menu()
        tick()
        for i = 1, AgentLink.DECISION_REFUSALS do
            local d = last("/decision")
            assert.is_table(d, "re-sent " .. i .. ": " .. trail())
            reply(d, 400, { error = "a decision has status, id and options" })
            tick()
        end
        reply(last("/decision"), 400, { error = "x" })
        tick(3)
        assert.is_nil(last("/decision"), "no more re-sends")
        assert.are.equal("lost", AgentLink.state)
        assert.truthy(tostring(AgentLink.reason):find("refused the decision", 1, true))
    end)

    it("FM6b. a /decision answered 409 says hello again, and the decision follows it", function()
        pair_from_menu()
        blue_menu()
        tick()
        reply(last("/decision"), 409, { error = "not the connected game (say hello first)" })
        local h = last("/hello")
        assert.is_table(h, trail())
        reply(h, 200, { ok = true, agent = "connected", resumed = true })
        tick()
        assert.is_table(last("/decision"), trail())
    end)

    it("FT3b. a 401 opens the pairing panel with the reason", function()
        pair_from_menu()
        blue_menu()
        tick()
        reply(last("/poll"), 401, { error = "missing or wrong token" })
        assert.are.equal("true", attrs["engineAgentPanel.active"])
        assert.truthy(tostring(attrs["engineAgentPanelReason.text"]):find("no longer knows", 1, true))
    end)

    it("FT3c. a hello the bridge refuses (it cannot play this game): its words on the panel and in the chat", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
        local why = "The connector cannot play this game: run the installer again."
        reply(last("/hello"), 401, { error = "refused", refused = why })
        assert.is_false(AgentLink.paired())
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_nil(Bot.remote_sink, "no decision is handed to the bridge")
        assert.are.equal("true", attrs["engineAgentPanel.active"])
        assert.are.equal(why, tostring(attrs["engineAgentPanelReason.text"]))
        local found = false
        for _, line in ipairs(said) do
            found = found or line:find(why, 1, true) ~= nil
        end
        assert.is_true(found, "the reason is said in the chat")
    end)

    it("FT5b. the stall clock is per request: polls answered in turn are never given up", function()
        pair_from_menu()
        for _ = 1, 3 do
            for _ = 1, AgentLink.STALL_PUMPS - 5 do
                AgentLink.pump()
            end
            reply(last("/poll"), 200, { kind = "idle" })
        end
        assert.are.equal(4, #all("/poll"), trail())
        assert.are.equal(1, #open("/poll"))
    end)

    it("FT5c. a post with no callback is sent again after STALL_PUMPS pumps", function()
        pair_from_menu()
        blue_menu()
        tick()
        assert.are.equal(1, #all("/decision"))
        for _ = 1, AgentLink.STALL_PUMPS + 1 do
            AgentLink.pump()
        end
        assert.are.equal(2, #all("/decision"), trail())
        assert.are.equal(1, #open("/decision") - 1, "the first is never answered; the second is in flight")
    end)

    it("FT5. a poll with no callback is given up after STALL_PUMPS pumps; its late reply does nothing", function()
        pair_from_menu()
        local first = last("/poll")
        for _ = 1, AgentLink.STALL_PUMPS do
            AgentLink.pump()
        end
        assert.are.equal(1, #all("/poll"), "a held poll is not a stall")
        AgentLink.pump()
        assert.are.equal(2, #all("/poll"))
        assert.are.equal(1, #open("/poll") - (first.done and 0 or 1))
        reply(first, 200, { kind = "idle" })
        assert.are.equal(2, #all("/poll"), "the old poll's reply sends nothing")
    end)

    it("FT6. a reply with no response code is a failure", function()
        local st = AgentLink._read({ is_error = false, text = '{"ok":true}' })
        assert.are.equal(0, st)
    end)

    it("FS1. a refused answer restarts the clock, and the popup says it was refused", function()
        pair_from_menu()
        blue_menu()
        tick()
        local b = last("/decision").body
        reply(last("/decision"), 200, { ok = true })
        wait_s(80)
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = "99" })
        drain_posts()
        local acks = all("/delivered")
        assert.is_false(acks[#acks].body.ok, "refused: no such option")
        wait_s(20)
        assert.are_not.equal("true", attrs["engineAgentStuck.active"], "20 s since the refused answer")
        wait_s(70)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        local text = attrs["engineAgentStuckText.text"]
        assert.truthy(text:find("refused the agent's last answer", 1, true), text)
        assert.are.equal("Blue (Agent): no accepted answer for 1:30", AgentLink.thinking_text("player2"))
    end)

    it("FS2. Keep waiting on the toggle's confirm closes it only: the 90 s offer still comes", function()
        pair_from_menu()
        blue_menu()
        tick()
        wait_s(60)
        onBotSeatToggle()
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        _G.onAgentStuckWait(nil)
        assert.are.equal("false", attrs["engineAgentStuck.active"])
        wait_s(30)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        assert.truthy(attrs["engineAgentStuckText.text"]:find("no answer for 1:30", 1, true))
    end)

    it("FS3. Switch to Normal before the hello came back still tells the bridge", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN })
        Bot.stop()
        State.set_bot_driving(true)
        local h = last("/hello")
        _G.onAgentStuckSwitch(nil)
        assert.is_false(State.is_remote("player2"))
        reply(h, 200, { ok = true, agent = "connected", resumed = false })
        local bye = last("/bye")
        assert.is_table(bye, trail())
        assert.are.equal("switched", bye.body.reason)
        assert.are.equal(0, #all("/poll"), "no poll for a switched seat")
        reply(bye, 200, { ok = true })
        -- (owner, 2026-12-28) the game's link is gone; the token is kept for the next agent game
        assert.are.equal("paired", AgentLink.state)
        assert.is_nil(AgentLink.game_id)
    end)

    it("FS4. after a switch the agent's option provider is gone, and a dead bridge's /bye is given up", function()
        pair_from_menu()
        blue_menu()
        tick()
        reply(last("/decision"), 200, { ok = true })
        assert.is_function(Bot.remote_options)
        _G.onAgentStuckSwitch(nil)
        assert.is_nil(Bot.remote_options)
        for _ = 1, AgentLink.BYE_TRIES do
            local b = last("/bye")
            assert.is_table(b, trail())
            reply(b, 0, nil)
            AgentLink.run_parked()
        end
        assert.are.equal("off", AgentLink.state)
    end)

    it("FH1. a hello refused 409 is said once, retried a few times, then the panel opens with the reason", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN })
        Bot.stop()
        for _ = 1, AgentLink.HELLO_CONFLICTS do
            local h = last("/hello")
            assert.is_table(h, trail())
            reply(h, 409, { error = "another game is connected" })
            AgentLink.run_parked()
        end
        assert.is_nil(last("/hello"), "not retried forever")
        assert.are.equal("unpaired", AgentLink.state)
        assert.are.equal("true", attrs["engineAgentPanel.active"])
        assert.truthy(tostring(attrs["engineAgentPanelReason.text"]):find("another game", 1, true))
        assert.is_true(said_has("connected to another game"))
    end)

    it("FG1. with two players seated only Red may use the agent's panels and the agent toggle", function()
        pair_from_menu()
        blue_menu()
        tick()
        State.hot_seat = false
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        onBotSeatToggle({ color = "Blue" })
        assert.are_not.equal("true", attrs["engineAgentStuck.active"])
        _G.onAgentStuckSwitch({ color = "Blue" })
        assert.is_true(State.is_remote("player2"), "Blue cannot hand the agent's seat to the bot")
        onBotSeatToggle({ color = "Red" })
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        _G.onAgentStuckSwitch({ color = "Red" })
        assert.is_false(State.is_remote("player2"))
        State.hot_seat = true
    end)

    it("FG2. the pairing panel's handlers take Red's clicks only while two players are seated", function()
        _G.setupVsAgent({ color = "Red" })
        State.hot_seat = false
        State.players.player1.color = "Red"
        _G.onAgentCodeChanged({ color = "Blue" }, "123456")
        assert.are.equal("", AgentLink.typed)
        _G.onAgentCodeChanged({ color = "Red" }, "123456")
        _G.onAgentPair({ color = "Blue" })
        assert.are.equal(0, #all("/pair"))
        _G.onAgentPair({ color = "Red" })
        assert.are.equal(1, #all("/pair"))
        State.hot_seat = true
    end)

    it("FQ1. the deck query reaches AgentView.query", function()
        pair_from_menu()
        local seen = {}
        stub(AgentView, "query", function(req)
            seen[#seen + 1] = req.op
            return { deck = {} }
        end)
        reply(last("/poll"), 200, { kind = "query", qid = 3, req = { op = "deck" } })
        assert.are.same({ "deck" }, seen)
        assert.is_nil(last("/query_result").body.result.error)
    end)

    it("FB3. the same answer delivered twice (a lost poll reply, answered again) runs once", function()
        pair_from_menu()
        local d = blue_menu()
        tick()
        local b = last("/decision").body
        reply(last("/decision"), 200, { ok = true })
        local code = end_code(b)
        local ans = { kind = "answer", id = b.id, gen = b.gen, code = code }
        reply(last("/poll"), 200, ans)
        assert.is_true(last("/delivered").body.ok)
        local after = State.pending_decision
        assert.are_not.equal(d, after)
        drain_posts()
        local answers = Bot.remote_status().answers
        reply(last("/poll"), 200, ans)
        drain_posts()
        local acks = all("/delivered")
        assert.is_false(acks[#acks].body.ok, "the second delivery is refused")
        assert.are.equal(answers, Bot.remote_status().answers, "nothing ran twice")
        assert.are.equal(after, State.pending_decision)
    end)
end)

-- =========================================================================
-- V. The verifier round (round 12d; docs/progress/phase_4f.md section 7, "Verifier round"): one example per item
-- =========================================================================

describe("S156 V -- the verifier round", function()
    local function said_has(needle)
        for _, s in ipairs(said) do
            if s:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---A reloaded agent game: unpaired, the panel open, the loop parked (R2's reload).
    local function reloaded()
        pair_from_menu()
        blue_menu()
        tick()
        local saved_fields = Bot.save_fields()
        web.reqs = {}
        Bot.after_load({ vs_bot = true, bot_levels = { player2 = "hard" }, bot_remote = saved_fields.bot_remote }, true)
        Bot.stop()
        State.set_bot_driving(true)
        assert.are.equal("unpaired", AgentLink.state, "precondition: the reload waits for a code")
    end

    ---Every open request on the post lane fails (a dead bridge); then the parked retries run. `n` rounds.
    local function dead_bridge(n)
        for _ = 1, n do
            for _, r in ipairs(open()) do
                if r.route ~= "/poll" then
                    reply(r, 0, nil)
                end
            end
            AgentLink.run_parked()
        end
    end

    local function store_json()
        local store, n = {}, 0
        stub(JSON, "encode", function(v)
            n = n + 1
            store["S156V#" .. n] = v
            return "S156V#" .. n
        end)
        stub(JSON, "decode", function(s)
            return store[s]
        end)
    end

    it("V1. a reload: a code typed, Pair, then Cancel -- the late 200 pairs nothing", function()
        store_json()
        reloaded()
        _G.onAgentCodeChanged(nil, "222333")
        _G.onAgentPair(nil)
        assert.are.equal("pairing", AgentLink.state)
        local p = last("/pair")
        assert.is_table(p, trail())
        _G.onAgentCancel(nil)
        assert.are.equal("unpaired", AgentLink.state, "the reloaded seat keeps waiting")
        reply(p, 200, { ok = true, token = TOKEN .. "late" })
        -- catches: the Cancel's generation bump removed (the late reply pairs the link and says hello)
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_false(AgentLink.paired())
        assert.are.equal(0, #all("/hello"), trail())
        -- and Pair works again from the panel
        _G.onAgentPair(nil)
        assert.are.equal(2, #all("/pair"), trail())
    end)

    it("V2. a post queued before the end's /bye is capped too: a dead bridge never holds the bye back", function()
        pair_from_menu()
        AgentLink._post("/delivered", { game_id = AgentLink.game_id, id = 1, ok = true })
        -- the bridge dies: the acknowledgement is retried for a while before the game ends
        dead_bridge(AgentLink.BYE_TRIES + 2)
        assert.is_table(last("/delivered"), "precondition: still retried while the game runs: " .. trail())
        State.game_result = { winner = "player1", reason = "mastery" }
        AgentLink.pump()
        dead_bridge(2 * AgentLink.BYE_TRIES + 2)
        State.game_result = nil
        -- catches: the cap read on the bye alone (the acknowledgement retried forever, the bye never sent)
        assert.is_true(#all("/bye") >= 1, "the bye was sent: " .. trail())
        assert.are.equal("off", AgentLink.state, trail())
        for _, r in ipairs(open()) do
            -- (the last poll of the dropped generation is still open in this fake; its reply does nothing)
            assert.are.equal("/poll", r.route, "nothing left on the post lane: " .. trail())
        end
    end)

    it("V3. after the 3-strike hello panel a re-pair's 409 is retried and said again", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN })
        Bot.stop()
        for _ = 1, AgentLink.HELLO_CONFLICTS do
            reply(last("/hello"), 409, { error = "another game is connected" })
            AgentLink.run_parked()
        end
        assert.are.equal("unpaired", AgentLink.state, "precondition: the panel after three 409s")
        said = {}
        _G.onAgentCodeChanged(nil, "222333")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN .. "2" })
        reply(last("/hello"), 409, { error = "another game is connected" })
        -- catches: AL.conflicts kept past the panel (the first 409 of the new pairing gives up at once, unsaid)
        assert.is_true(said_has("connected to another game"), table.concat(said, " | "))
        assert.are.equal("lost", AgentLink.state)
        AgentLink.run_parked()
        assert.is_table(last("/hello"), "the hello is retried: " .. trail())
    end)

    it("V4. a 401 on a post queued before the end's /bye: the link is dropped, never re-paired to poll", function()
        pair_from_menu()
        AgentLink._post("/delivered", { game_id = AgentLink.game_id, id = 1, ok = true })
        local d = last("/delivered")
        local pr0 = #all("/pair_request")
        State.game_result = { winner = "player1", reason = "mastery" }
        AgentLink.pump()
        reply(d, 401, { error = "missing or wrong token" })
        local n1 = #web.reqs
        -- the game is over: nobody is left to tell (the bridge no longer knows the token); no pairing panel
        assert.are.equal("off", AgentLink.state, trail())
        assert.are_not.equal("true", attrs["engineAgentPanel.active"])
        for _ = 1, 5 do
            AgentLink.pump()
            AgentLink.run_parked()
        end
        State.game_result = nil
        -- catches: the queue cleared with over_sent kept (re-paired, the bye never sent, polling on)
        assert.are.equal(0, #all("/pair_request") - pr0, "no code asked for: " .. trail())
        assert.are.equal(n1, #web.reqs, "nothing sent after the 401: " .. trail())
    end)

    it("V5. a 401 on a post in flight when Blue is switched to the bot: dropped, no pairing panel", function()
        pair_from_menu()
        blue_menu()
        tick()
        reply(last("/decision"), 200, { ok = true })
        AgentLink._post("/delivered", { game_id = AgentLink.game_id, id = 1, ok = true })
        local d = last("/delivered")
        _G.onAgentStuckSwitch(nil)
        assert.is_false(State.is_remote("player2"), "precondition: Blue is the bot's")
        assert.is_table(last("/delivered"), "precondition: the acknowledgement is still in flight")
        reply(d, 401, { error = "missing or wrong token" })
        -- catches: the switch's queued /bye not read as the game's last word (unpaired, the panel for a bot seat)
        assert.are.equal("off", AgentLink.state, trail())
        assert.are_not.equal("true", attrs["engineAgentPanel.active"])
    end)
end)

-- live_setup_g1 (fault 1): a frozen or backgrounded TTS read as a lost poll reply made the bridge re-open answered
-- decisions. The poll now names the last answer it received (`got`); the bridge re-sends only on that word.
describe("S156 G -- the poll names the answer it received (live_setup_g1)", function()
    local function menu_and_end_code()
        pair_from_menu()
        blue_menu()
        tick()
        local b = last("/decision").body
        reply(last("/decision"), 200, { ok = true })
        local end_code = nil
        for _, o in ipairs(b.options) do
            if o.kind == "end" then
                end_code = o.code
            end
        end
        assert.is_string(end_code, "the menu lists end")
        return b, end_code
    end

    it("G1. every poll names the last answer received: 0 before any, its seq after one", function()
        local b, end_code = menu_and_end_code()
        assert.are.equal(0, last("/poll").body.got, "nothing received yet")
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = end_code, seq = 7 })
        drain_posts()
        assert.are.equal(7, last("/poll").body.got, trail())
    end)

    it("G2. a lost poll reply leaves `got` where it was", function()
        local b, end_code = menu_and_end_code()
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = end_code, seq = 3 })
        drain_posts()
        reply(last("/poll"), 0, nil)
        for _ = 1, 40 do
            AgentLink.pump()
            AgentLink.run_parked()
            if last("/poll") then
                break
            end
        end
        assert.is_table(last("/poll"), "polling again: " .. trail())
        assert.are.equal(3, last("/poll").body.got)
    end)

    it("G3. a second copy of an answer already received is not delivered again", function()
        local b, end_code = menu_and_end_code()
        local calls = 0
        local real = Bot.remote_answer
        stub(Bot, "remote_answer", function(id, gen, ans)
            calls = calls + 1
            return real(id, gen, ans)
        end)
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = end_code, seq = 5 })
        local acks = #all("/delivered")
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = end_code, seq = 5 })
        assert.are.equal(1, calls, "delivered once")
        assert.are.equal(acks, #all("/delivered"), "no second ack (a refusal would read as the answer's outcome)")
        assert.are.equal(1, #open("/poll"), "polling again: " .. trail())
    end)

    it("G4. a new hello starts `got` again at 0", function()
        local b, end_code = menu_and_end_code()
        reply(last("/poll"), 200, { kind = "answer", id = b.id, gen = b.gen, code = end_code, seq = 9 })
        assert.are.equal(9, AgentLink.got_seq)
        AgentLink._hello()
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true })
        assert.are.equal(0, AgentLink.got_seq)
    end)
end)

-- 2026-12-11 (owner): "Need help?" on the pairing panel, opened by its button or by itself after 10 s with no
-- digit typed; "Play Normal instead"; the Hard button's outline and its note on the menu.
describe("S156 H -- the pairing panel's help", function()
    it("H1. closed when the panel opens; opens by itself after 10 s when nothing was typed", function()
        _tts_mock.wait_time_defer(true)
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal("false", attrs["engineAgentHelp.active"])
        assert.are.equal(tostring(AgentLink.PANEL_HEIGHT.closed), attrs["engineAgentPanel.height"])
        local found = false
        for i = 1, _tts_mock.wait_time_pending() do
            found = found or _tts_mock.wait_time_seconds(i) == 10
        end
        assert.is_true(found, "a 10 s timer")
        _tts_mock.wait_time_step()
        assert.are.equal("true", attrs["engineAgentHelp.active"])
        assert.are.equal(tostring(AgentLink.PANEL_HEIGHT.help), attrs["engineAgentPanel.height"])
        assert.are.equal("Hide help", attrs["engineAgentHelpBtn.text"])
    end)

    it("H2. it stays closed when a digit was typed; a closed panel is not reopened", function()
        _tts_mock.wait_time_defer(true)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "12")
        _tts_mock.wait_time_step()
        assert.are.equal("false", attrs["engineAgentHelp.active"])
        _G.onAgentCancel(nil)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCancel(nil)
        _tts_mock.wait_time_step()
        assert.is_false(AgentLink.help_open)
    end)

    it("H3. the button opens and hides it; a player who hid it is not overruled by the timer", function()
        _tts_mock.wait_time_defer(true)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentHelpToggle(nil)
        assert.are.equal("true", attrs["engineAgentHelp.active"])
        _G.onAgentHelpToggle(nil)
        assert.are.equal("false", attrs["engineAgentHelp.active"])
        assert.are.equal("Need help?", attrs["engineAgentHelpBtn.text"])
        _tts_mock.wait_time_step()
        assert.are.equal("false", attrs["engineAgentHelp.active"])
    end)

    it("H5. the XML: the steps, both links as read-only fields, the Hard outline and its note", function()
        local xml = UI_Engine.get_xml()
        assert.truthy(xml:find("https://github.com/rafaljanwojcik/malediction-engine/releases/latest", 1, true))
        assert.truthy(xml:find("https://youtu.be/o2YHRmCs1BA?t=44", 1, true))
        assert.truthy(xml:find("Play Malediction with me in Tabletop Simulator", 1, true))
        assert.truthy(xml:find('onClick="onAgentHelpToggle"', 1, true))
        -- Hard is the bright button of the three (owner, 2026-12-11); Normal is muted like Easy
        local hard = xml:match('<Button id="engineVsBotHardBtn".-/>')
        local normal = xml:match('<Button id="engineVsBotMenuBtn".-/>')
        assert.truthy(hard:find('colors="#6AA8F0', 1, true))
        assert.truthy(normal:find('colors="#3A6E9E', 1, true))
        assert.is_nil(xml:find("onAgentPlayNormal", 1, true))
        assert.truthy(xml:find('id="engineVsBotHardNote"', 1, true))
    end)
end)

describe("S247 N -- Tabletop Simulator 2.0 holds the first request until the player allows it", function()
    it("N1. a code request with no reply shows the Permissions hint; the reply clears it", function()
        _tts_mock.wait_time_defer(true)
        _G.setupVsAgent({ color = "Red" })
        local id = AgentLink._watch_id
        assert.are.equal("", attrs["engineAgentPanelReason.text"] or "")
        -- the watch's timer, PERMISSION_HINT_S later: the request is still unanswered
        assert.is_true(AgentLink._permission_hint_check(id))
        assert.are.equal(AgentLink.PERMISSION_HINT, attrs["engineAgentPanelReason.text"])
        assert.truthy(AgentLink.PERMISSION_HINT:find("Allow for This Mod", 1, true))
        reply(last("/pair_request"), 200, { ok = true })
        assert.are.equal("", attrs["engineAgentPanelReason.text"] or "")
    end)

    it("N2. an answered request never shows it (a missing bridge answers at once, status 0)", function()
        _tts_mock.wait_time_defer(true)
        _G.setupVsAgent({ color = "Red" })
        local id = AgentLink._watch_id
        reply(last("/pair_request"), 0, "")
        assert.is_false(AgentLink._permission_hint_check(id))
        assert.are_not.equal(AgentLink.PERMISSION_HINT, attrs["engineAgentPanelReason.text"])
    end)

    it("N3. Pair with no reply shows it in place of 'pairing...'; the reply's own line replaces it", function()
        _tts_mock.wait_time_defer(true)
        _G.setupVsAgent({ color = "Red" })
        -- AMENDED S410: the code request is left unanswered (an answered one proves the address allowed: no hint)
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        assert.are.equal("pairing...", attrs["engineAgentPanelReason.text"])
        assert.is_true(AgentLink._permission_hint_check(AgentLink._watch_id))
        assert.are.equal(AgentLink.PERMISSION_HINT, attrs["engineAgentPanelReason.text"])
        reply(last("/pair"), 403, { tries_left = 4 })
        assert.truthy(attrs["engineAgentPanelReason.text"]:find("wrong code", 1, true))
    end)

    it("N4. an older request's timer does not speak for a newer one, and not once paired or off", function()
        _tts_mock.wait_time_defer(true)
        _G.setupVsAgent({ color = "Red" })
        local old = AgentLink._watch_id
        reply(last("/pair_request"), 200, { ok = true })
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        assert.is_false(AgentLink._permission_hint_check(old))
        _G.onAgentCancel(nil)
        assert.is_false(AgentLink._permission_hint_check(AgentLink._watch_id))
    end)
end)
