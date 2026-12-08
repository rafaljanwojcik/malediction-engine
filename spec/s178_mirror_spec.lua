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

describe("S178 SN -- the snapshot", function()
    local kept
    before_each(function()
        AgentView.install("player2")
        SN.baseline()
        kept = { cur = AgentView.cur, hs = AgentView.husk_seen, lm = AgentView.log_mark }
    end)
    after_each(function()
        AgentView.cur, AgentView.husk_seen, AgentView.log_mark = kept.cur, kept.hs, kept.lm
        SN._last = nil
    end)

    it("SN1. the opponent's hand and deck are placeholders of the same count, its private looks are dropped", function()
        blue_menu()
        State.players.player1.hand = { SECRET_HAND, SECRET_HAND, "Diehard" }
        AgentView.private = { player1 = { "you saw " .. SECRET_DECK }, player2 = { "your own look" } }
        local text = SN.capture({ seat = "player2" })
        assert.is_nil(text:find(SECRET_HAND, 1, true), "Red's hand")
        assert.is_nil(text:find(SECRET_DECK, 1, true), "Red's deck and private look")
        assert.is_truthy(text:find("your own look", 1, true), "Blue's own look ships")
        -- hand 3 + deck 1 (the private look is not shipped at all)
        assert.are.equal(4, count(text, SN.PLACEHOLDER))
    end)

    it("SN1b. the other seat's view: Blue's hand is the hidden one", function()
        blue_menu()
        State.players.player2.hand = { "Blue Secret Card" }
        local text = SN.capture({ seat = "player1" })
        assert.is_nil(text:find("Blue Secret Card", 1, true))
        assert.is_truthy(text:find(SECRET_HAND, 1, true), "Red's own hand ships for Red's view")
    end)

    it(
        "SN2. a capture spread over steps with Bot.tick between them equals one capture taken at its first step",
        function()
            pair_from_menu()
            AgentLink.mirror = false
            blue_menu()
            tick()
            local whole = SN.capture({ seat = "player2" })
            local ticks_before = Bot._remote.cur.ticks
            local text, job, steps = sliced({ seat = "player2" }, 40, function()
                tick() -- the remote decision waits: the tick writes Bot._remote.cur.ticks and the eval caches
            end)
            assert.is_true(steps > 2, "the capture took several steps")
            assert.is_true(Bot._remote.cur.ticks > ticks_before, "ticks ran between the steps")
            assert.is_truthy(job)
            assert.are.equal(whole, text)
        end
    )

    it(
        "SN2b. a table bigger than one step is written over several steps; the text is the one-call capture's",
        function()
            blue_menu()
            local big = {}
            for i = 1, 1000 do
                big[i] = { n = i, s = "entry " .. i }
            end
            AgentView.mastery_hist = big
            local whole = SN.capture({ seat = "player2" })
            local text, job, steps = sliced({ seat = "player2" }, 50, nil)
            assert.are.equal(whole, text)
            assert.is_true(steps >= 20, "steps " .. tostring(steps))
            assert.is_nil(job.partial)
        end
    )

    it(
        "SN3. a board change between two steps does not reach the capture: the text is the board at its first step",
        function()
            blue_menu()
            local first = SN.capture({ seat = "player2" })
            local moved = false
            local text = sliced({ seat = "player2" }, 40, function(k)
                if k == 2 and not moved then
                    moved = true
                    State.units.T.position = { 3, 1, 4 }
                end
            end)
            assert.is_true(moved)
            assert.are.equal(first, text)
            assert.is_nil(text:find("[3,1,4]", 1, true))
        end
    )

    it("SN3b. a game that changes at every step still gives the text of the first step's instant", function()
        blue_menu()
        State.units.T.health = 100
        local first = SN.capture({ seat = "player2" })
        local n = 0
        local text = sliced({ seat = "player2" }, 10, function()
            n = n + 1
            State.units.T.health = 100 + n -- every step sees a new board
        end)
        assert.is_true(n > 3)
        assert.are.equal(first, text)
    end)

    it("SN4. the journal ships from the agent seat's cursor; the rest of the snapshot is untouched", function()
        blue_menu()
        local J = AgentView.J
        for i = 1, 6 do
            J.lines[i] = { kind = "result", text = "line " .. i }
        end
        J.cursor.player2 = 4
        local g = SN.decode(SN.capture({ seat = "player2" }))
        assert.are.equal(5, g.roots["~jbase"])
        local text = SN.capture({ seat = "player2" })
        assert.is_nil(text:find('"line 3"', 1, true))
        assert.is_truthy(text:find('"line 5"', 1, true))
        assert.is_truthy(text:find('"line 6"', 1, true))
        J.cursor.player2 = 0
        assert.is_truthy(SN.capture({ seat = "player2" }):find('"line 1"', 1, true), "cursor 0: every line")
    end)

    it("SN5. the terrain is named by its signature once the bridge holds it", function()
        blue_menu()
        State.terrain_pieces = { { guid = "tp1", name = "Rock", position = { 1, 1, 2 }, regions = { {}, {} } } }
        local sig = SN.terrain_sig()
        local full = SN.decode(SN.capture({ seat = "player2" }))
        assert.is_table(full.roots["State.terrain_pieces"])
        assert.is_number(full.roots["State.terrain_pieces"].r)
        local ref = SN.decode(SN.capture({ seat = "player2", terrain_known = sig }))
        assert.are.same({ t = sig }, ref.roots["State.terrain_pieces"])
        State.terrain_pieces[1].position = { 5, 1, 2 }
        local moved = SN.decode(SN.capture({ seat = "player2", terrain_known = sig }))
        assert.is_number(moved.roots["State.terrain_pieces"].r, "a moved piece ships in full again")
    end)

    it("SN6. live addresses of the key tables ride along (the bot keys memories by tostring(State.units))", function()
        blue_menu()
        local g = SN.decode(SN.capture({ seat = "player2" }))
        local found = false
        for i = 2, #g.addr, 2 do
            found = found or g.addr[i] == tostring(State.units)
        end
        assert.is_true(found)
    end)

    ---A v4 write-back text: `paths` maps a path to a graph text (SN.graph_text of a plain value, or a raw graph).
    local function wb4(seq, paths, rows)
        local parts = {}
        local names = {}
        for p in pairs(paths) do
            names[#names + 1] = p
        end
        table.sort(names)
        for _, p in ipairs(names) do
            parts[#parts + 1] = '"' .. p .. '":' .. paths[p]
        end
        return '{"v":4,"seq":'
            .. seq
            .. ',"w":{'
            .. table.concat(parts, ",")
            .. "}"
            .. (rows and (',"rows":' .. rows) or "")
            .. "}"
    end
    local G = SN.graph_text

    it(
        "SN7. a write-back writes data of the writable paths, each of its shape; a live table only as an anchor",
        function()
            -- (round 4, F-D) the writable paths are the few that code inside TTS reads; the view's own memory is
            -- the mirror's (this test used AgentView.cur's list / item / id: now only its staged_idx crosses)
            blue_menu()
            AgentView.cur = { old = true, staged_idx = 1 }
            local wb = wb4(1, {
                ["AgentView.cur"] = '{"fields":{"staged_idx":' .. G(4) .. "}}",
                -- (amended, S178 round 6 part two, REVIEW6A I-B write-back half: a tried key has the bot's own
                -- "<kind>:<name>@<ap>" form; the free word "Kill" is refused now)
                ["Bot._tried"] = '{"root":{"r":1},"tabs":[[["act","unit_id","names"],[{"a":"act"},"T",{"r":2}]],'
                    .. '[["spell:Healing Light@2"],[true]]]}',
                ["AgentView.J.cursor.player2"] = G(7),
            })
            local ok, why = SN.apply_writeback(wb, "player2", {})
            assert.is_true(ok, why)
            assert.is_true(AgentView.cur.old, "a record is written field by field (the others stay)")
            assert.are.equal(4, AgentView.cur.staged_idx)
            assert.are.equal(State.current_activation, Bot._tried.act, "the anchor is the activation itself")
            assert.are.same({ ["spell:Healing Light@2"] = true }, Bot._tried.names)
            assert.are.equal(7, AgentView.J.cursor.player2)
            Bot._tried = nil
            AgentView.cur = { item = nil, id = 0 }
        end
    )

    it(
        "SN7b. all or nothing: one path outside the allowlist, or one value of no known form, and nothing is written",
        function()
            blue_menu()
            AgentView.cur = { keep = true, staged_idx = 1 }
            local round0 = State.round
            local ok, why = SN.apply_writeback(
                wb4(1, { ["AgentView.cur"] = '{"fields":{"staged_idx":' .. G(9) .. "}}", ["State.round"] = G(99) }),
                "player2",
                {}
            )
            assert.is_false(ok)
            assert.is_truthy(why:find("no write-back may touch", 1, true))
            assert.are.equal(1, AgentView.cur.staged_idx, "the allowed entry was not written either")
            assert.are.equal(round0, State.round)
            -- a reference to a capture's table (round 2's { s = id }) is no form a write-back has
            ok = SN.apply_writeback(
                wb4(1, { ["AgentView.cur"] = '{"fields":{"staged_idx":{"root":{"s":3},"tabs":[]}}}' }),
                "player2",
                {}
            )
            assert.is_false(ok)
            assert.are.equal(1, AgentView.cur.staged_idx)
            -- the other seat's paths are not this seat's
            ok = SN.apply_writeback(wb4(1, { ["AgentView.J.cursor.player1"] = G(3) }), "player2", {})
            assert.is_false(ok)
            assert.is_false((SN.apply_writeback("not json", "player2", {})))
            -- round 2's format is refused whole
            assert.is_false((SN.apply_writeback('{"v":3,"g":{"root":{"r":1},"tabs":[[[],[]]]}}', "player2", {})))
        end
    )

    it("SN7c. a take path removes only the told lines (what TTS added meanwhile stays)", function()
        -- (round 4, F-D: AgentView.husk_seen is the mirror's own now; the merge path left is AgentView.private)
        -- (amended, S178 round 8, VERIFY8 F1 / M-A: the path is "take" now -- the write-back is the list of TTS's own
        -- lines the mirror told, and TTS removes them; the merge only set keys, so a told line was never taken)
        local private0 = AgentView.private
        AgentView.private = { player1 = {}, player2 = { "1" } }
        table.insert(AgentView.private.player2, "2") -- an observer in TTS, after the capture
        assert.is_true(SN.apply_writeback(wb4(1, { ["AgentView.private.player2"] = G({ "1" }) }), "player2", {}))
        assert.are.same({ "2" }, AgentView.private.player2)
        assert.is_false((SN.apply_writeback(wb4(1, { ["AgentView.private.player2"] = G({ "3" }) }), "player2", {})))
        AgentView.private = private0
    end)

    it("SN7d. the mirror side: a write-back carries only what changed since the load, cumulatively", function()
        blue_menu()
        AgentView.cur = { staged_idx = 1 }
        -- the mirror's state after a load (no restore in this process: the shipped roots are the live ones)
        local g = SN.decode(SN.capture({ seat = "player2" }))
        SN._last = { g = g, built = {}, vals = {} }
        SN.wb_begin()
        assert.is_nil(SN.writeback(), "nothing changed: no write-back")
        AgentView.cur.staged_idx = 2
        local w1 = SN.writeback()
        assert.is_truthy(w1:find('"AgentView.cur":{"fields":{"staged_idx":', 1, true))
        assert.is_truthy(w1:find('"seq":1', 1, true))
        AgentView.J.cursor.player2 = (AgentView.J.cursor.player2 or 0) + 5
        local w2 = SN.writeback()
        assert.is_truthy(w2:find('"AgentView.cur"', 1, true), "cumulative: the earlier change is still in it")
        assert.is_truthy(w2:find('"AgentView.J.cursor.player2"', 1, true))
        assert.is_truthy(w2:find('"seq":2', 1, true), "numbered")
        assert.is_nil(w2:find('"State.', 1, true))
        -- (round 4, F-D) the view's own memory never travels
        AgentView.log_mark = 5
        assert.is_nil(SN.writeback():find('"AgentView.log_mark"', 1, true))
        SN._last = nil
        AgentView.cur = { item = nil, id = 0 }
        AgentView.log_mark = 0
    end)
end)

---(round 4, F-A) the built-in bot took decision `st`: the bridge was told, nothing was built here.
local function bot_took(st, why_part)
    local b = nil
    for _, r in ipairs(web.reqs) do
        if r.route == "/decided_by_bot" then
            b = r.body
        end
    end
    for _, j in ipairs(AgentLink.queue) do
        if j.route == "/decided_by_bot" then
            b = j.body
        end
    end
    assert.is_table(b, "the bridge is told: " .. trail())
    assert.are.equal(st.id, b.id)
    if why_part then
        assert.is_truthy(tostring(b.reason):find(why_part, 1, true), tostring(b.reason))
    end
    local nd = 0
    for _, r in ipairs(web.reqs) do
        if r.route == "/decision" then
            nd = nd + 1
        end
    end
    assert.are.equal(0, nd, "never built here: " .. trail())
    assert.is_table(Bot._remote.once, "the decision is the bot's")
    assert.is_nil(Bot._remote.cur, "no agent item in front of the seat")
    return b
end

describe("S178 AM -- AgentLink's mirror mode", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    local function pair_mirror(stamp, rows_too, slow_ok)
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
        local h = last("/hello")
        assert.are.equal(STAMP, h.body.stamp, "the hello names the mod's stamp")
        reply(
            h,
            200,
            { ok = true, agent = "connected", resumed = false, mirror = { stamp = stamp, slow_ok = slow_ok } }
        )
        if not rows_too then
            -- the AM specs: the body from the bridge, the rows built here (phase I); the AP specs: the rows too
            AgentView.rows_defer = nil
        end
        Bot.stop()
        State.set_bot_driving(true)
    end

    it(
        "AM1. the bridge's stamp equals the mod's: the sink posts a snapshot, not a body; no secret card in it",
        function()
            pair_mirror(STAMP)
            assert.is_true(AgentLink.mirror)
            blue_menu()
            tick()
            assert.are.equal(0, #all("/decision"))
            local r = last("/snapshot")
            assert.is_table(r, "the snapshot was posted: " .. trail())
            local st = Bot.remote_status()
            assert.is_truthy(
                r.data:find('^{"game_id":"' .. AgentLink.game_id .. '","id":' .. st.id .. ',"gen":' .. st.gen)
            )
            local g = SN.decode(r.data)
            assert.are.equal(STAMP, g.snapshot.code)
            assert.are.equal("player2", g.snapshot.seat)
            assert.is_nil(r.data:find(SECRET_HAND, 1, true))
            assert.is_nil(r.data:find(SECRET_DECK, 1, true))
            assert.are.equal("Bearer " .. TOKEN, r.headers.Authorization)
            tick(10)
            assert.are.equal(1, #all("/snapshot"), "one decision, one snapshot")
        end
    )

    it("AM2. another stamp (or none): the body is built here, as before", function()
        pair_mirror("ffffffffffffffff")
        assert.is_false(AgentLink.mirror)
        blue_menu()
        tick()
        assert.are.equal(0, #all("/snapshot"))
        assert.are.equal(1, #all("/decision"))
    end)

    it("AM3. (round 4, F-A) the bridge cannot mirror this one: the built-in bot takes it, never built here", function()
        pair_mirror(STAMP)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/snapshot"), 200, { ok = false, fallback = true, why = "free text", code = "needs_engine" })
        bot_took(st, "needs the live engine")
        assert.are.equal(1, AgentLink.stats.bot_decided)
        -- the next tick is the bot's own answer (the take-over's path, for this one decision)
        local said0 = #said
        assert.are_not.equal("remote", tick())
        assert.is_true(#said >= said0)
    end)

    it("AM4. (round 3, group 3) a spell position prompt goes to the bridge too (its probe travels by name)", function()
        pair_mirror(STAMP)
        blue_menu()
        assert.is_nil(AgentLink.MIRROR_LOCAL, "(round 4) no prompt type is built here: the list is gone")
        assert.is_true(AgentLink._mirror_ok({ id = 99, gen = 1, type = "action_select_spell_slot_position" }))
    end)

    it("AM5. the reply's write-back is applied (allowlisted paths); the clock holds while the bridge builds", function()
        pair_mirror(STAMP)
        blue_menu()
        tick(5)
        local r = last("/snapshot")
        assert.is_truthy(r.data:find('"serial":', 1, true), "the envelope names its capture")
        local st = Bot.remote_status()
        assert.is_true(Bot.remote_wait_s() > 0, "ticks ran before the reply")
        assert.are.equal(0, AgentLink.wait_s(), "the build is not the agent's time")
        reply(r, 200, {
            ok = true,
            id = st.id,
            serial = AgentLink.mirror_serial,
            writeback = { v = 4, seq = 1, w = { ["AgentView.J.cursor.player2"] = { root = 7, tabs = {} } } },
            -- (S178 round 7, REVIEW7A L-E) amended: the mod keeps only TTS's own terrain signature ("sig1": any text)
            terrain = AgentSnapshot.terrain_sig(),
        })
        assert.are.equal(7, AgentView.J.cursor.player2)
        assert.is_string(AgentSnapshot.terrain_sig(), "fixture: a terrain")
        assert.are.equal(AgentSnapshot.terrain_sig(), AgentLink.mirror_terrain)
        assert.are.equal(1, AgentLink.stats.writebacks)
        assert.are.equal(0, AgentLink.wait_s(), "shown now: the clock starts here")
        tick(4)
        assert.is_true(AgentLink.wait_s() > 0, "and runs from here")
    end)

    it("AM5b. a write-back naming a path outside the allowlist is refused whole: the body is built here", function()
        pair_mirror(STAMP)
        blue_menu()
        tick()
        local r = last("/snapshot")
        local st = Bot.remote_status()
        local round0 = State.round
        reply(r, 200, {
            ok = true,
            id = st.id,
            serial = AgentLink.mirror_serial,
            writeback = {
                v = 4,
                seq = 1,
                w = {
                    ["AgentView.J.cursor.player2"] = { root = 9, tabs = {} },
                    ["State.round"] = { root = 99, tabs = {} },
                },
            },
        })
        assert.are.equal(round0, State.round)
        assert.are_not.equal(9, AgentView.J.cursor.player2)
        bot_took(st, "write-back was refused")
    end)

    it("AM6. a poll reply's write-backs are applied before its answer; one for another capture is dropped", function()
        pair_mirror(STAMP)
        blue_menu()
        tick()
        local r = last("/snapshot")
        local st = Bot.remote_status()
        local serial = AgentLink.mirror_serial
        reply(r, 200, { ok = true, id = st.id, serial = serial })
        local seen_at_answer = nil
        local real = Bot.remote_answer
        stub(Bot, "remote_answer", function(...)
            seen_at_answer = AgentView.J.cursor.player2
            return real(...)
        end)
        local function wb(n)
            return { v = 4, seq = n, w = { ["AgentView.J.cursor.player2"] = { root = n, tabs = {} } } }
        end
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            code = "1",
            writebacks = {
                { id = st.id, serial = serial + 50, wb = wb(41) },
                { id = st.id, serial = serial, wb = wb(42) },
                { id = st.id, serial = serial - 1, wb = wb(43) },
            },
        })
        assert.are.equal(42, seen_at_answer, "applied before the answer")
        assert.are.equal(2, AgentLink.stats.wb_dropped, "another capture's (newer or older) is dropped")
        assert.is_nil(AgentLink.mirror_cur, "answered: no later write-back of its builds applies")
    end)

    it(
        "AM7. a capture that stops advancing is given up after MIRROR_STALL_PUMPS pump steps: the bot takes it",
        function()
            pair_mirror(STAMP)
            blue_menu()
            stub(AgentLink, "_next_frame", function() end) -- the frame scheduler lost the next step (a CLR exception)
            stub(SN, "SLICE_ENTRIES", 5)
            tick()
            assert.is_table(AgentLink.mirror_pending, "a capture is under way")
            assert.are.equal(0, #all("/decision"))
            -- (the first pump sees the capture's one step: the stall counts from there)
            local st = Bot.remote_status()
            for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
                AgentLink.pump()
            end
            assert.is_nil(AgentLink.mirror_pending)
            assert.are.equal(0, #all("/snapshot"))
            bot_took(st, "capture stopped")
        end
    )

    it("AM8. past the fail cap the mod never builds the agent's decision itself: the seat pauses", function()
        pair_mirror(STAMP)
        AgentLink.mirror_fails = AgentLink.MIRROR_FAIL_CAP
        blue_menu()
        tick()
        assert.are.equal(0, #all("/snapshot"))
        assert.are.equal(0, #all("/decision"), "no body built here: " .. trail())
        assert.is_false(AgentLink.paired())
        assert.are.equal("unpaired", AgentLink.state)
        assert.is_nil(Bot.remote_sink, "the seat waits for a new pairing")
        assert.are.equal(AgentLink.MIRROR_PAUSE_LINE, AgentLink.reason)
    end)

    it(
        "AM8b. a bridge that allows the slow path (AGENT_BRIDGE_ALLOW_SLOW): past the cap the body is built here",
        function()
            pair_mirror(STAMP, nil, true)
            AgentLink.mirror_fails = AgentLink.MIRROR_FAIL_CAP
            blue_menu()
            tick()
            assert.are.equal(0, #all("/snapshot"))
            assert.are.equal(1, #all("/decision"))
            assert.is_true(AgentLink.paired())
        end
    )
    -- review B: every exit of the capture and post path ends SHOWN, RESENT, LOCAL or MOVED ON (lua/agent_link.lua)
    local function frames()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        return q,
            function(n)
                for _ = 1, n or #q do
                    local fn = table.remove(q, 1)
                    if not fn then
                        return
                    end
                    fn()
                end
            end
    end

    local function am9(slow_ok)
        assert.are.equal(5, AgentLink.MIRROR_FAIL_CAP)
        assert.is_true(AgentLink.MIRROR_STALL_PUMPS <= 30, "a bounded latch")
        pair_mirror(STAMP, nil, slow_ok)
        local lines = {}
        stub(AgentLink, "_say", function(t)
            lines[#lines + 1] = t
        end)
        for k = 1, 5 do
            blue_menu()
            tick()
            local st = Bot.remote_status()
            reply(last("/snapshot"), 200, { ok = false, fallback = true, why = "refused " .. k })
            assert.are.equal(k, AgentLink.mirror_fails)
            local tell = last("/decided_by_bot")
            assert.is_table(tell, trail())
            if k == 5 then
                assert.is_true(tell.body.mirror_off, "the bridge is told the mirror is off")
                assert.are.equal(not slow_ok or nil, tell.body.paused, "and whether the seat paused")
            end
            if not (k == 5 and not slow_ok) then
                reply(tell, 200, { ok = true })
            end
            -- the bot's own answer moves the game on (here: the decision is simply cleared)
            State.pending_decision = nil
            State.current_activation = nil
            Bot._remote.once = nil
            Engagement.update()
            for uid in pairs(State.units) do
                State.units[uid] = nil
            end
            local _ = st
        end
        assert.are.equal(5, AgentLink.mirror_fails)
        if slow_ok then
            assert.are.equal(2, #lines, "one line the first time the bot takes one, one when the mirror turns off")
        else
            assert.are.equal(2, #lines, "one line the first time the bot takes one, one when the seat pauses")
            assert.truthy(lines[2]:find(AgentLink.MIRROR_PAUSE_LINE, 1, true), lines[2])
            assert.is_false(AgentLink.paired(), "the link is dropped")
            assert.are.equal(AgentLink.MIRROR_PAUSE_LINE, AgentLink.reason, "the pairing panel says why and the fix")
        end
        blue_menu()
        tick()
        assert.are.equal(5, #all("/snapshot"), "no snapshot after the cap")
        assert.are.equal(slow_ok and 1 or 0, #all("/decision"), "built here only when the bridge allows it")
    end

    it("AM9. after MIRROR_FAIL_CAP (5) bot-taken decisions in a row the seat pauses, and the chat says so", function()
        am9(false)
    end)

    it("AM9b. with a bridge that allows the slow path the mirror turns off instead (the path before it)", function()
        am9(true)
    end)

    it("AM10. an OK reply and a hello reset the fallback count", function()
        pair_mirror(STAMP)
        blue_menu()
        AgentLink.mirror_fails = 3
        tick()
        local st = Bot.remote_status()
        reply(last("/snapshot"), 200, { ok = true, id = st.id, serial = AgentLink.mirror_serial })
        assert.are.equal(0, AgentLink.mirror_fails)
        AgentLink.mirror_fails = AgentLink.MIRROR_FAIL_CAP
        AgentLink._hello()
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, mirror = { stamp = STAMP } })
        assert.are.equal(0, AgentLink.mirror_fails)
    end)

    it("AM11. a stamp that differs only in its last character is another code", function()
        pair_mirror(STAMP:sub(1, 15) .. (STAMP:sub(16) == "0" and "1" or "0"))
        assert.is_false(AgentLink.mirror)
    end)

    it(
        "AM12. (round 3, group 3) placement goes to the bridge too (the piece's footprint travels in the cache)",
        function()
            assert.is_nil(AgentLink.MIRROR_LOCAL, "(round 4) no prompt type is built here: the list is gone")
            pair_mirror(STAMP)
            assert.is_true(AgentLink._mirror_ok({ id = 1, gen = 1, type = "placement" }))
        end
    )

    it("AM13. a link _unstick during a capture keeps it: the snapshot is still posted (review B B1)", function()
        pair_mirror(STAMP)
        blue_menu()
        local q, run = frames()
        stub(SN, "SLICE_ENTRIES", 20)
        tick()
        assert.is_true(#q > 0, "the capture spans frames")
        AgentLink._unstick()
        run(10000)
        local r = last("/snapshot")
        assert.is_table(r, "the decision was not lost: " .. trail())
    end)

    it("AM14. the decision moving on during a capture posts nothing for it (MOVED ON)", function()
        pair_mirror(STAMP)
        blue_menu()
        local q, run = frames()
        stub(SN, "SLICE_ENTRIES", 20)
        tick()
        assert.is_true(#q > 0)
        Bot._remote.cur.id = Bot._remote.cur.id + 100 -- another decision is current now
        run(10000)
        assert.are.equal(0, #all("/snapshot"))
        assert.are.equal(0, #all("/decision"))
    end)

    it("AM15. a second send cancels the first capture: one snapshot", function()
        pair_mirror(STAMP)
        blue_menu()
        local _, run = frames()
        stub(SN, "SLICE_ENTRIES", 20)
        tick()
        run(1) -- (round 5, REVIEW5B H-G: the capture starts in a frame of its own, not inside the sink)
        local first = AgentLink.mirror_pending and AgentLink.mirror_pending.job
        assert.is_table(first, "a capture under way")
        local p = Bot._RM.packet(Bot._remote.cur)
        AgentLink.sink(p)
        assert.is_true(first.cancel, "the first capture is stopped (not left to run its steps)")
        run(10000)
        assert.are.equal(1, #all("/snapshot"), trail())
    end)

    it(
        "AM16. a 4xx (413, 400) or a reply that is not JSON: the built-in bot takes it (round 4, F-A), counted",
        function()
            local cases = { { 413, { error = "body too large" } }, { 400, { error = "x" } }, { 200, "not json" } }
            for _, case in ipairs(cases) do
                pair_mirror(STAMP)
                blue_menu()
                AgentLink.mirror_fails = 0
                tick()
                local r = last("/snapshot")
                assert.is_table(r, trail())
                local st = Bot.remote_status()
                reply(r, case[1], case[2])
                assert.are.equal(1, AgentLink.mirror_fails, tostring(case[1]))
                bot_took(st)
                assert.is_nil(AgentLink.mirror_cur, "no mirror decision is kept")
                State.pending_decision = nil
                State.current_activation = nil
                web.reqs = {}
                AgentLink.disarm()
            end
        end
    )

    it("AM17. a 409 says hello again (RESENT), never the local build", function()
        pair_mirror(STAMP)
        blue_menu()
        tick()
        local n = #all("/hello")
        reply(last("/snapshot"), 409, { error = "unknown game" })
        assert.are.equal(n + 1, #all("/hello"))
        assert.are.equal(0, #all("/decision"))
    end)
    -- S178 phase II: the rows come from the bridge too (Bot.ROWS_PENDING, recipes, Bot.remote_set_options)
    ---The bridge's reply text with the rows (exact: the recipes' graph text, as the bridge passes it on).
    local function rows_reply(st, rec)
        return '{"ok":true,"id":'
            .. st.id
            .. ',"serial":'
            .. AgentLink.mirror_serial
            .. ',"writeback":{"v":4,"seq":1,"w":{},"rows":'
            .. SN.graph_text(rec)
            .. "}}"
    end

    local function recipes_now()
        -- what the mirror would build from this state: the rows, then their recipes
        local cur = Bot._remote.cur
        local rows = AgentView.rows(cur.item, "local")
        local rec, why = AgentView.recipes()
        return rec, why, rows
    end

    it(
        "AP1. the rows wait for the bridge: one snapshot, no rows built here, nothing re-sent while it builds",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            local built = 0
            local real = AgentView.rows
            stub(AgentView, "rows", function(item, mode)
                if mode == "local" then
                    built = built + 1
                end
                return real(item, mode)
            end)
            tick()
            local cur = Bot._remote.cur
            assert.is_true(cur.rows_pending, "the rows are the bridge's")
            assert.is_nil(cur.options)
            assert.are.equal(0, built, "no rows built in TTS")
            local r = last("/snapshot")
            assert.is_table(r, trail())
            local sends = Bot._remote.sends
            tick(10)
            assert.is_true(cur.rows_pending, "still the bridge's")
            assert.are.equal(sends, Bot._remote.sends, "never handed to the sink again while pending")
            assert.are.equal(0, Bot._remote.rows_local or 0, "never built here while the bridge holds it")
            assert.are.equal(1, #all("/snapshot"), "never re-sent while pending")
            assert.are.equal(0, #all("/decision"))
            assert.are.equal(0, built, "never rebuilt here while the bridge holds it")
            assert.are.equal(0, AgentLink.wait_s(), "the build is not the agent's time")
        end
    )

    it("AP2. the recipes install the same rows; an answer then runs the row", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local cur = Bot._remote.cur
        local rec, why, local_rows = recipes_now()
        assert.is_table(rec, "the rows travel: " .. tostring(why))
        local st = Bot.remote_status()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        assert.is_nil(cur.rows_pending)
        assert.are.equal(#local_rows, #cur.options)
        for i, row in ipairs(cur.options) do
            assert.are.equal(local_rows[i].label, row.label)
            assert.are.same(local_rows[i].value, row.value)
        end
        assert.are.equal(1, AgentLink.stats.rows_mirrored)
        local ok = Bot.remote_answer(st.id, st.gen, { code = tostring(#cur.options) })
        assert.is_true(ok)
    end)

    it("AP3. an answer before the rows is not refused: it waits for them, then runs", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local n0 = AgentLink.stats.refused
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        assert.is_table(AgentLink.mirror_parked, "parked")
        assert.are.equal(n0, AgentLink.stats.refused)
        local rec = recipes_now()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        assert.is_nil(AgentLink.mirror_parked)
        assert.is_table(last("/delivered"), trail())
        assert.is_true(last("/delivered").body.ok, "delivered once the rows were in")
    end)

    it("AP4. the bridge refuses (or its rows cannot be read): the built-in bot takes it (round 4, F-A)", function()
        for _, bad in ipairs({
            { ok = false, fallback = true, why = "x" },
            {
                ok = true,
                writeback = {
                    v = 4,
                    seq = 1,
                    w = {},
                    rows = { root = { r = 1 }, tabs = { { { 1 }, { { r = 2 } } }, { { "o" }, { 5 } } } },
                },
            },
            {
                ok = true,
                writeback = {
                    v = 4,
                    seq = 1,
                    w = {},
                    -- an option with no label
                    rows = {
                        root = { r = 1 },
                        tabs = { { { 1 }, { { r = 2 } } }, { { "o" }, { { r = 3 } } }, { {}, {} } },
                    },
                },
            },
        }) do
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            bad.id, bad.serial = st.id, AgentLink.mirror_serial
            reply(last("/snapshot"), 200, bad)
            bot_took(st)
            State.pending_decision = nil
            State.current_activation = nil
            web.reqs = {}
            AgentLink.disarm()
        end
    end)

    it("AP5. a builder that lost the item (no capture, no post): the built-in bot takes it at the next tick", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        assert.is_true(Bot._remote.cur.rows_pending)
        -- the post was dropped (a CLR exception skipped its callback; the queue was cleared)
        AgentLink.queue = {}
        AgentLink.mirror_pending = nil
        local st = Bot.remote_status()
        local rl0 = Bot._remote.rows_local or 0
        tick()
        assert.are.equal(rl0, Bot._remote.rows_local or 0, "never built here")
        bot_took(st, "never received")
    end)

    it(
        "AP6. Bot: an answer for an item whose rows are not installed is refused cleanly (no count, nothing sent)",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local sends = Bot._remote.sends
            local ok, why = Bot.remote_answer(st.id, st.gen, { code = "1" })
            assert.is_false(ok)
            assert.is_truthy(why:find("not ready", 1, true))
            assert.are.equal(0, Bot._remote.cur.refusals)
            assert.are.equal(sends, Bot._remote.sends)
            -- a stale answer (another id) while pending: refused, and the pending item is not sent again
            Bot.remote_answer(st.id + 7, st.gen, { code = "1" })
            assert.are.equal(sends, Bot._remote.sends, "a stale answer never re-sends a pending item")
            assert.is_true(Bot._remote.cur.rows_pending)
            -- rows for another id or generation, or after the decision moved on: refused
            assert.is_false((Bot.remote_set_options(st.id + 1, st.gen, {})))
            assert.is_false((Bot.remote_set_options(st.id, st.gen + 1, {})))
            assert.is_true((Bot.remote_set_options(st.id, st.gen, { { label = "x", value = "end" } })))
            assert.is_false((Bot.remote_set_options(st.id, st.gen, {})), "installed once")
        end
    )
end)
