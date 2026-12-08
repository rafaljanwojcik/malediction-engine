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
describe("S178 round 3 FL -- the decision flow", function()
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

    local function repair(stamp)
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN .. "2", protocol = 1 })
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, mirror = { stamp = stamp } })
    end

    local function the_rows()
        local rows = AgentView.rows(Bot._remote.cur.item, "local")
        local rec = AgentView.recipes()
        return rec, rows
    end

    it("FL1 (R1). a 401 on the snapshot, re-paired to a bridge without the mirror: the answer is delivered", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        reply(last("/snapshot"), 401, { error = "unknown token" })
        assert.is_nil(AgentLink.mirror_wait, "nothing of the old pairing is waited for")
        repair("ffffffffffffffff")
        assert.is_false(AgentLink.mirror)
        tick(3)
        assert.is_table(Bot._remote.cur.options, "rows built here")
        local st = Bot.remote_status()
        local answers0 = Bot._remote.answers
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        tick(2)
        assert.is_nil(AgentLink.mirror_parked)
        assert.are.equal(1, Bot._remote.answers - answers0, "the answer must be delivered")
    end)

    it("FL1b (R1b). re-paired to a mirror bridge: the answer waits for the new capture's rows, then runs", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        reply(last("/snapshot"), 401, { error = "unknown token" })
        repair(STAMP)
        tick(3)
        local st = Bot.remote_status()
        local s = last("/snapshot")
        assert.is_table(s, "the item was sent again: " .. trail())
        local answers0 = Bot._remote.answers
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        assert.is_table(AgentLink.mirror_parked, "parked while the new capture's rows are on their way")
        local rec = the_rows()
        reply(s, 200, rows_reply(st, rec))
        assert.is_nil(AgentLink.mirror_parked)
        assert.are.equal(1, Bot._remote.answers - answers0)
    end)

    -- (round 4, F-A) FL2b ("the rebuilt rows are the shown ones: the answer runs") is deleted with the rebuild: the
    -- mod never rebuilds rows the bridge showed; the built-in bot takes the decision instead.
    it(
        "FL2 (R2). the bridge showed its rows, then the reply is refused: the parked answer is told the bot took it",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
            assert.is_table(AgentLink.mirror_parked)
            -- a 200 ok (the bridge showed its body) whose write-back the mod refuses
            reply(last("/snapshot"), 200, {
                ok = true,
                id = st.id,
                serial = AgentLink.mirror_serial,
                writeback = { v = 4, seq = 1, w = { ["State.round"] = { root = 99, tabs = {} } } },
            })
            assert.are.equal(0, Bot._remote.answers, "an answer chosen from the bridge's rows never runs on other rows")
            assert.are.equal(0, #all("/decision"), "nothing built here")
            local d = nil
            for _, j in ipairs(AgentLink.queue) do
                if j.route == "/delivered" then
                    d = j.body
                end
            end
            d = d or (last("/delivered") and last("/delivered").body)
            assert.is_table(d, trail())
            assert.is_false(d.ok)
            assert.is_truthy(tostring(d.reason):find("taken by the built-in bot", 1, true), tostring(d.reason))
        end
    )

    it("FL3 (R3). a hello during the snapshot's post: its late reply is MOVED ON, never a counted fallback", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local s1 = last("/snapshot")
        local ser1 = AgentLink.mirror_serial
        local st = Bot.remote_status()
        local rec = the_rows()
        AgentLink._hello()
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, mirror = { stamp = STAMP } })
        tick(2)
        local f0, rl0 = AgentLink.stats.bot_decided, Bot._remote.rows_local or 0
        reply(s1, 200, rows_reply(st, rec, ser1))
        tick(2)
        assert.are.equal(f0, AgentLink.stats.bot_decided, "no decision taken by the bot")
        assert.are.equal(rl0, Bot._remote.rows_local or 0, "no rows built here")
        assert.are.equal(0, #all("/decision"))
    end)

    it("FL4 (R4). a dead bridge (rows never come): the clock counts again after the grace, the popup comes", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        reply(last("/snapshot"), 0, nil)
        local w = AgentLink.BUILD_GRACE_S + AgentLink.STUCK_S + 5
        stub(Bot, "remote_wait_s", function()
            return w
        end)
        assert.is_true(AgentLink.wait_s() >= AgentLink.STUCK_S, "wait " .. tostring(AgentLink.wait_s()))
        assert.are.equal(60, AgentLink.BUILD_GRACE_S)
    end)

    it(
        "FL5 (R5). the snapshot's post was dropped: the bot takes the item; an answer to it is told so, never parked",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            AgentLink.queue = {}
            AgentLink.mirror_pending = nil
            -- (round 4, F-A) nothing holds the rows: never built here, the built-in bot takes the decision
            assert.is_true(AgentLink._rows_busy(st.id))
            assert.is_table(Bot._remote.once)
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
            assert.is_nil(AgentLink.mirror_parked, "a stale wait parks nothing")
            local told = nil
            for _, j in ipairs(AgentLink.queue) do
                if j.route == "/delivered" then
                    told = j.body
                end
            end
            assert.is_table(told, trail())
            assert.is_truthy(tostring(told.reason):find("taken by the built-in bot", 1, true), tostring(told.reason))
        end
    )

    it("FL6 (F1). a mirror row with an out-of-range move: the engine refuses it, the unit stays", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = { { o = { label = "move far", send = { action = "move", destination = { 39, 1.1, 39 } } } } }
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        local p0 = { State.units.T.position[1], State.units.T.position[3] }
        Bot.remote_answer(st.id, st.gen, { code = "1" })
        for _ = 1, 5 do
            tick()
        end
        assert.are.same(p0, { State.units.T.position[1], State.units.T.position[3] })
        assert.are.equal(2, State.current_activation and State.current_activation.ap)
    end)

    it("FL7 (F2). a capture that MOVES ON leaves no build hold behind: the next item's clock is its own", function()
        pair_mirror(STAMP, true)
        blue_menu()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        stub(SN, "SLICE_ENTRIES", 20)
        local w = 10
        stub(Bot, "remote_wait_s", function()
            return w
        end)
        tick(3)
        assert.are.equal(10, AgentLink.popup.build_from)
        local id0 = Bot._remote.cur.id
        Bot._remote.cur.id = id0 + 100 -- moved on
        while #q > 0 do
            table.remove(q, 1)()
        end
        w = 50
        AgentLink._building(id0 + 100)
        assert.are.equal(50, AgentLink.popup.build_from, "the new item's hold starts at its own build")
    end)

    -- the round-2 mutations that survived: each must turn one of these red
    it(
        "FLm1. parking keys on the generation too: an answer for the same id, another generation, is not parked",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen + 1, code = "1" })
            assert.is_nil(AgentLink.mirror_parked)
        end
    )

    it("FLm2. a parked answer is delivered only for its own item: another id's is told back unused", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        assert.is_table(AgentLink.mirror_parked)
        local parked = AgentLink.mirror_parked
        AgentLink.mirror_parked = { kind = "answer", id = st.id + 5, gen = st.gen, code = "1" }
        local rec = the_rows()
        local a0 = AgentLink.stats.answers
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        assert.are.equal(0, Bot._remote.answers, "another item's answer never runs on this item")
        -- (REVIEW3B m6) it is told back as not used, never dropped silently
        assert.are.equal(a0 + 1, AgentLink.stats.answers)
        local d = last("/delivered")
        assert.is_table(d)
        assert.are.equal(st.id + 5, d.body.id)
        assert.is_false(d.body.ok)
        assert.is_nil(AgentLink.mirror_parked)
        assert.is_truthy(parked)
    end)

    it("FLm3. a poll reply's item does not run after the link started again (its generation)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            code = "1",
            writebacks = { { id = st.id, serial = AgentLink.mirror_serial, wb = { v = 4, seq = 1, w = {} } } },
        })
        AgentLink.gen = AgentLink.gen + 1 -- the link started again before the item's frame
        local n0 = AgentLink.stats.answers
        while #q > 0 do
            table.remove(q, 1)()
        end
        assert.are.equal(n0, AgentLink.stats.answers, "the item of a dead generation ran")
        assert.is_nil(AgentLink.mirror_parked, "the item of a dead generation parked an answer")
    end)

    it("FLm4. a stale id shown never moves the clock", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        AgentLink.popup.base, AgentLink.popup.base_id, AgentLink.popup.build_from = 3, st.id, 1
        AgentLink._decision_shown(st.id + 9)
        assert.are.equal(3, AgentLink.popup.base)
        assert.are.equal(st.id, AgentLink.popup.base_id)
        assert.are.equal(1, AgentLink.popup.build_from)
    end)

    it("FLm5. the stamp: another code is told once in the chat, and the mirror stays off", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
        reply(last("/hello"), 200, { ok = true, agent = "connected", mirror = { stamp = "0000000000000000" } })
        assert.is_false(AgentLink.mirror)
        local n = 0
        for _, m in ipairs(said) do
            if m:find("another version of the game code", 1, true) then
                n = n + 1
            end
        end
        assert.are.equal(1, n)
        AgentLink._hello()
        reply(last("/hello"), 200, { ok = true, agent = "connected", mirror = { stamp = "0000000000000000" } })
        n = 0
        for _, m in ipairs(said) do
            if m:find("another version of the game code", 1, true) then
                n = n + 1
            end
        end
        assert.are.equal(1, n, "once per game")
    end)
end)
