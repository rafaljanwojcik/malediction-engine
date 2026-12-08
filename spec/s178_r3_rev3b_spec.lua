-- luacheck: ignore 211/all 211/trail 211/count 211/sliced 211/recipes_now 211/pair_from_menu
-- S178 round 3, group 2: the decision flow (round 2's flow verifier, scratchpad mirror_review2_b R1-R5, F1, F2, and
-- the mutations that survived round 2). Set-up copied from spec/s178_mirror_spec.lua.
-- S178 phase I (docs/progress/phase_4l.md "Stage 3"): lua/agent_snapshot.lua (capture, slicing, redaction, the
-- journal from the cursor, the terrain by signature, live addresses, write-backs) and the mirror mode of
-- lua/agent_link.lua (the stamp handshake, the snapshot post, fallbacks, write-backs, the stuck clock, the latch).
-- The engine set-up and the scripted WebRequest are spec/s156_agent_link_spec.lua's.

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
require("agent_snapshot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- 12 HP
local SECRET_HAND = "Healing Light" -- Red's hand: never in anything sent to the agent
local SECRET_DECK = "Diehard" -- Red's deck
local TOKEN = "tok_S156_secret_0123456789abcdef"

local saved = {}
local said
local attrs -- luacheck: ignore 241 (the HUD writes, kept as s156 keeps them)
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
-- S178 phase I: the snapshot (lua/agent_snapshot.lua) and the mirror mode of lua/agent_link.lua
-- =========================================================================

local SN = AgentSnapshot
local STAMP = "s178spec0stamp00"

local function count(s, needle)
    local n, i = 0, 1
    while true do
        local a = s:find(needle, i, true)
        if not a then
            return n
        end
        n, i = n + 1, a + #needle
    end
end

---A sliced capture driven by hand: `between(step)` runs after each step that is not the last.
local function sliced(opts, budget, between)
    local steps = {}
    local text_out, job_out = nil, nil
    local function sched(fn)
        steps[#steps + 1] = fn
    end
    SN.capture_async(opts, sched, function(t, j)
        text_out, job_out = t, j
    end, budget)
    local k = 0
    while #steps > 0 do
        k = k + 1
        if between then
            between(k)
        end
        table.remove(steps, 1)()
    end
    return text_out, job_out, k
end

-- =========================================================================
-- Round 3, group 2: the decision flow (round 2's flow verifier: M-1, its minors, the surviving mutations)
-- =========================================================================
-- REVIEW3B (round 3 review of groups 1+2, flow / fidelity lens): the reviewer's repros RB1-RB5 (scratchpad
-- mirror_review3_b spec/zz_rev3b_spec.lua), asserting the SAFE outcome, and the M2 cover.
describe("S178 round 3 REVIEW3B", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    local function pair_mirror(stamp, rows_too)
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false, mirror = { stamp = stamp } })
        if not rows_too then
            AgentView.rows_defer = nil
        end
        Bot.stop()
        State.set_bot_driving(true)
    end

    local function rows_reply(st, rec, serial, w)
        return '{"ok":true,"id":'
            .. st.id
            .. ',"serial":'
            .. (serial or AgentLink.mirror_serial)
            .. ',"writeback":{"v":4,"seq":1,"w":{'
            .. (w or "")
            .. '},"rows":'
            .. SN.graph_text(rec)
            .. "}}"
    end

    local function the_rows()
        local rows = AgentView.rows(Bot._remote.cur.item, "local")
        local rec = AgentView.recipes()
        return rec, rows
    end

    ---The /delivered bodies sent or still queued behind a post in flight, in order.
    local function delivered()
        local out = {}
        for _, r in ipairs(all("/delivered")) do
            out[#out + 1] = r.body
        end
        for _, j in ipairs(AgentLink.queue) do
            if j.route == "/delivered" and not j.busy then
                out[#out + 1] = j.body
            end
        end
        return out
    end

    -- (round 4, F-A) RB1, RB1b and RB1c (the rebuilt decision's revision) are deleted with the rebuild: the mod never
    -- rebuilds rows the bridge showed; the built-in bot takes the decision instead (spec/s178_r4_spec.lua FA*).
    it("RB2 (M1). a bridge build over the stall guard: never posted twice, its reply is taken", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local s1 = last("/snapshot")
        assert.is_table(s1)
        local rec = the_rows()
        local rl0 = Bot._remote.rows_local or 0
        for k = 1, AgentLink.STALL_PUMPS + 5 do
            -- (the held poll is answered as a live bridge does, every 20 s: only the /snapshot post is long)
            local pl = last("/poll")
            if pl and k % 20 == 0 then
                reply(pl, 200, { kind = "idle" })
            end
            AgentLink.pump()
        end
        assert.are.equal(1, #all("/snapshot"), "not re-posted while the bridge builds")
        assert.are.equal(rl0, Bot._remote.rows_local or 0, "not given up either: the bridge is still building")
        assert.are.equal(0, AgentLink.stats.bot_decided)
        reply(s1, 200, rows_reply(Bot.remote_status(), rec))
        assert.is_nil(Bot._remote.cur.rows_pending, "a build the bridge finished reaches the seat")
    end)

    it("RB2b (M1). past the hard bound the built-in bot takes the decision once (round 4), never re-posted", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local rl0 = Bot._remote.rows_local or 0
        -- (S178 round 7, K-A) amended: the held poll is answered as a live bridge does, every 20 s (as RB2a). Left
        -- unanswered, the POLL lane stalled first (STALL_PUMPS < SNAPSHOT_STALL_PUMPS) and the bot took the decision
        -- for that reason; another lane's stall now makes the capture again once (spec s178_r7 K-A4). This example
        -- is the hard bound of the /snapshot itself.
        for k = 1, AgentLink.SNAPSHOT_STALL_PUMPS + 2 do
            local pl = last("/poll")
            if pl and k % 20 == 0 then
                reply(pl, 200, { kind = "idle" })
            end
            AgentLink.pump()
        end
        assert.are.equal(1, #all("/snapshot"), "never re-posted")
        assert.are.equal(rl0, Bot._remote.rows_local or 0, "never built here")
        assert.are.equal(1, AgentLink.stats.bot_decided, "the bot took it, once")
        assert.is_table(Bot._remote.once)
    end)

    it("RB3 (m1). a hello with a parked answer never counts an engine refusal against the agent", function()
        pair_mirror(STAMP, true)
        blue_menu()
        for k = 1, Bot.REMOTE_REFUSAL_CAP do
            tick()
            local st = Bot.remote_status()
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
            assert.is_table(AgentLink.mirror_parked, "parked " .. k)
            AgentLink._hello()
            reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, mirror = { stamp = STAMP } })
            local ds = delivered()
            assert.is_false(ds[#ds].ok, "told back unused")
        end
        assert.are.equal(0, Bot._remote.cur.refusals or 0, "no refusal counted")
        assert.is_falsy(Bot._remote.cur.final)
    end)

    it("RB4 (m3). a capture that throws in its first step: the bot takes the decision at once (round 4)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        stub(SN, "begin", function()
            error("boom")
        end)
        tick()
        assert.are.equal(1, AgentLink.stats.bot_decided, "at once, in the send itself")
        assert.are.equal(0, #all("/decision") + #all("/snapshot"))
    end)

    -- (round 4, F-A) RB5 (the rebuilt rows' digest) is deleted with the digest.
    it("M2-a. a 401 clears mirror_cur, mirror_wait and the parked answer", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        assert.is_table(AgentLink.mirror_parked)
        AgentLink.mirror_cur = { id = st.id, gen = st.gen, serial = AgentLink.mirror_serial, seq = 0 }
        AgentLink._token_refused()
        assert.is_nil(AgentLink.mirror_cur)
        assert.is_nil(AgentLink.mirror_wait)
        assert.is_nil(AgentLink.mirror_parked)
    end)

    it("M2-b. a hello clears the old wait and the parked answer, and tells the parked answer back", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        local w0 = AgentLink.mirror_wait
        assert.is_table(w0)
        local n0 = #delivered()
        AgentLink._hello()
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, mirror = { stamp = STAMP } })
        assert.is_nil(AgentLink.mirror_parked)
        assert.are.equal(n0 + 1, #delivered(), "the parked answer is told back")
        assert.are_not.equal(w0, AgentLink.mirror_wait, "the old wait is gone")
    end)

    it("M2-c. a reply whose serial differs from the capture is never shown as it", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        local f0 = AgentLink.stats.bot_decided
        reply(last("/snapshot"), 200, rows_reply(st, rec, AgentLink.mirror_serial + 7))
        assert.are.equal(f0 + 1, AgentLink.stats.bot_decided)
        assert.are.equal(0, #all("/decision"))
    end)

    it("M2-d. the reply is handled over frames: decode, write-back, rows and the parked answer apart", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        assert.is_true(Bot._remote.cur.rows_pending == true, "nothing installed in the reply's own call")
        local n = 0
        while #q > 0 do
            table.remove(q, 1)()
            n = n + 1
        end
        assert.is_true(n >= 3, "steps " .. n)
        assert.is_nil(Bot._remote.cur.rows_pending)
        assert.are.equal(1, Bot._remote.answers, "the parked answer ran in its own step")
    end)
    it(
        "M2-e. an answer that arrives while the reply is handled over frames parks, never runs on half-installed rows",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local rec = the_rows()
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            reply(last("/snapshot"), 200, rows_reply(st, rec))
            -- the decode ran; the write-back and the rows are still to come: the agent's answer arrives now
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
            assert.is_table(AgentLink.mirror_parked, "parked")
            assert.are.equal(0, Bot._remote.answers)
            while #q > 0 do
                table.remove(q, 1)()
            end
            assert.are.equal(1, Bot._remote.answers, "delivered once its rows are in")
        end
    )
end)
