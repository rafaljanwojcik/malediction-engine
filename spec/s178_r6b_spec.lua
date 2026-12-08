-- luacheck: ignore
-- (S178 round 6) REVIEW6B's repros, ported. F3 and SH1b; (round 6, part two) F2a, F2b with J-C's registry specs
-- JC0..JC6, and F1, F1b with J-D's (moved in from r7/zz_rev6b_open_red_spec.lua as each fix landed).
-- reviewer 6B repros (red = finding). Set-up copied from spec/s178_r5_spec.lua lines 1-437.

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
---Where string `needle` occurs in a snapshot text: the root paths that reach it.
local function where(text, needle)
    local g = SN.decode(text)
    local out, seen = {}, {}
    local function walk(v, path, depth)
        if type(v) == "string" then
            if v:find(needle, 1, true) then
                out[#out + 1] = path
            end
            return
        end
        if type(v) ~= "table" or depth > 12 then
            return
        end
        if v.r then
            if seen[v.r] then
                return
            end
            seen[v.r] = true
            local t = g.tabs[v.r]
            for i = 1, #t[1] do
                local k = t[1][i]
                walk(k, path .. ".<key>", depth + 1)
                walk(t[2][i], path .. "." .. tostring(type(k) == "table" and "<t>" or k), depth + 1)
            end
        end
    end
    for k, v in pairs(g.roots) do
        walk(v, k, 0)
    end
    table.sort(out)
    return table.concat(out, " ; ")
end

local function red_activation()
    card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
    State.players.player1.hand = { SECRET_HAND }
    State.players.player1.deck = { SECRET_DECK }
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    State.initiative = "player1"
    Engagement.update()
    local res = Actions.begin_activation("R")
    assert(res and res.valid, "Red's activation refused: " .. tostring(res and res.reason))
end

---Red's activation over; Blue's (the agent seat) begins (its menu raised by the engine).
local function blue_after_red()
    State.current_activation = nil
    State.pending_decision = nil
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.active_player = "player2"
    local res = Actions.begin_activation("T")
    assert(res and res.valid, "Blue's activation refused: " .. tostring(res and res.reason))
    Phases._prompt_action()
    local d = State.pending_decision
    assert(d and d.type == "action_choose_action" and d.player_key == "player2", "fixture: Blue's menu")
end

local function blue_snapshot()
    local d = blue_menu()
    Bot._remote.cur = { id = 1, pk = "player2", item = { pk = "player2", decision = d }, decision = d }
    return d
end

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
    return AgentView.recipes(), rows
end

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

local function hello_again()
    AgentLink._hello()
    reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, mirror = { stamp = STAMP } })
end

local function bot_told()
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
    return b
end

local function cursor_wb(seq, n)
    return { v = 4, seq = seq, w = { ["AgentView.J.cursor.player2"] = { root = n, tabs = {} } } }
end

-- =========================================================================
-- REVIEW 6B repros
-- =========================================================================
local function run_q(q, n)
    local g = 0
    while #q > 0 and g < (n or 5000) do
        g = g + 1
        table.remove(q, 1)()
    end
end

local function answer_open_delivered()
    for _ = 1, 10 do
        local o = open("/delivered")
        if #o == 0 then
            return
        end
        reply(o[1], 200, { ok = true })
    end
end

describe("REV6B F1 -- a refused decision's re-send (no rows pending) and an answer between reply steps", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "F3. s2_arm('fang', key, { target_id, attack_type }) as bot.lua builds it fits Bot.RECIPE_ARGS.s2_arm",
        function()
            card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
            -- the very call of bot.lua (the relic row: `before = Bot.recipe("s2_arm", "fang", key, { target_id =
            -- fang.target_id, attack_type = fang.attack_type })`), found refused in chained game GA decision 168
            local fn = Bot.recipe("s2_arm", "fang", "relic:fang_melee@0", { target_id = "R", attack_type = "melee" })
            local spec = Bot.recipe_of(fn)
            local ok, why = Bot.recipe_args_fit(spec.name, spec.args, "player2")
            assert.is_true(ok, "a row the mirror builds is refused by TTS's own shape table: " .. tostring(why))
        end
    )
end)

describe("REV6B cover -- SH1 as written cannot go red (no tick between the frames); the refusal path can", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "SH1b. rows installed, an answer the engine REFUSES lands before the next frame: the write-back stands",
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
            reply(
                last("/snapshot"),
                200,
                rows_reply(st, rec, nil, '"AgentView.J.cursor.player2":' .. SN.graph_text(77))
            )
            local guard = 0
            while #q > 0 and guard < 50 and Bot._remote.cur and Bot._remote.cur.rows_pending do
                guard = guard + 1
                table.remove(q, 1)()
            end
            assert.is_falsy(Bot._remote.cur.rows_pending, "fixture: the rows are installed")
            -- refused inline: RM.refuse re-sends at once (a new capture: the reply's epoch moves on)
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
            while #q > 0 and guard < 400 do
                guard = guard + 1
                table.remove(q, 1)()
            end
            assert.are.equal(
                77,
                AgentView.J.cursor.player2,
                "the write-back the shown decision was built with was taken back"
            )
        end
    )
end)

-- =========================================================================
-- (S178 round 6, part two) REVIEW6B J-C: every frame-continued chain is registered and watched (lua/agent_link.lua
-- AL._chain / AL._frame / AL._later; AL.pump -> AL._check_chains)
-- =========================================================================

---The enclosing module-level function of each line ("AL._poll", "SN.capture_async", "<top>").
local function enclosing(lines)
    local out, cur = {}, "<top>"
    for i, l in ipairs(lines) do
        local name = l:match("^    function ([%w_]+%.[%w_]+)%(") or l:match("^    local function ([%w_]+)%(")
        if name then
            cur = name
        end
        out[i] = cur
    end
    return out
end

local function read_lines(path)
    local f = assert(io.open(path, "r"))
    local t = {}
    for l in f:lines() do
        t[#t + 1] = l
    end
    f:close()
    return t
end

---Every scheduling call site of a file: { line, fn = enclosing function, what, text }
local function call_sites(path)
    local lines = read_lines(path)
    local fns = enclosing(lines)
    local out = {}
    for i, l in ipairs(lines) do
        local code = l:gsub("%-%-.*$", "")
        -- (a method call: "AL._after(", "AgentLink._next_frame(" -- never "put_after(")
        for _, pat in ipairs({ "Wait%.[%a_]+", "%._next_frame%(", "%._after%(", "%._frame%(", "%._later%(" }) do
            for m in code:gmatch(pat) do
                out[#out + 1] = { line = i, fn = fns[i], what = m:gsub("^%.", ""), text = l }
            end
        end
    end
    return out
end

local function chain_names()
    local names = {}
    for _, c in ipairs(AgentLink.chains) do
        names[#names + 1] = c.name
    end
    return names
end

describe("REV6B J-C -- every frame-continued chain is registered and watched", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("JC0. the Wait.* call sites of agent_link / agent_snapshot: only the registry's primitives", function()
        -- where each scheduling call may stand (the one exemption: the pump's own timer, the watchdog's clock)
        local allowed = {
            ["Wait.frames"] = { ["AL._next_frame"] = true },
            ["Wait.time"] = { ["AL._after"] = true },
            ["_next_frame("] = { ["AL._next_frame"] = true, ["AL._frame"] = true },
            ["_after("] = { ["AL._after"] = true, ["AL._later"] = true, ["AL._schedule"] = true },
        }
        local bad, n = {}, 0
        for _, path in ipairs({ "lua/agent_link.lua", "lua/agent_snapshot.lua" }) do
            for _, c in ipairs(call_sites(path)) do
                local rule = allowed[c.what]
                if c.what:match("^Wait%.") and not rule then
                    rule = {} -- Wait.condition, Wait.stop, ...: never
                end
                if rule then
                    n = n + 1
                    if not rule[c.fn] or path:match("agent_snapshot") then
                        bad[#bad + 1] = path .. ":" .. c.line .. " " .. c.what .. " in " .. c.fn
                    end
                end
            end
        end
        assert.is_true(n >= 6, "fixture: the census found the primitives' own calls (" .. n .. ")")
        assert.are.same({}, bad, "a continuation outside the chain registry")
        -- every AL._frame call names its chain first, every AL._later its name
        for _, c in ipairs(call_sites("lua/agent_link.lua")) do
            if c.what == "_frame(" and not c.text:match("function AL%._frame") then
                assert.is_truthy(
                    c.text:match("AL%._frame%([%w_%.]+,") or c.text:match("pcall%(AL%._frame, [%w_%.]+,"),
                    "AL._frame without its chain: " .. c.text
                )
            end
            if c.what == "_later(" and not c.text:match("function AL%._later") then
                assert.is_truthy(c.text:match('_later%("[%w_]+"'), "AL._later without its name: " .. c.text)
            end
        end
        assert.has_error(function()
            AgentLink._frame(nil, function() end)
        end)
    end)

    it("F2a. the /snapshot post frame is lost (capture done, post not queued): the seat never waits forever", function()
        pair_mirror(STAMP, true)
        blue_menu()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        tick()
        local st = Bot.remote_status()
        local g = 0
        while #q > 0 and g < 5000 and AgentLink.mirror_posting == nil do
            g = g + 1
            table.remove(q, 1)()
        end
        assert.is_not_nil(AgentLink.mirror_posting, "fixture: the capture is done, its post frame is queued")
        q = {} -- that frame's callback never comes
        local snaps = #all("/snapshot")
        for _ = 1, 400 do
            AgentLink.pump()
            tick()
            run_q(q)
        end
        local cur = Bot._remote.cur
        local moved = #all("/snapshot") > snaps
            or Bot._remote.once ~= nil
            or (AgentLink.stats.bot_decided or 0) > 0
            or not (cur and cur.id == st.id and cur.rows_pending)
        assert.is_true(moved, "400 pumps later the seat still waits for rows nobody builds: " .. trail())
    end)

    it("JC1. a lost post frame: the capture is made again ONCE (a new /snapshot), a second loss: the bot", function()
        pair_mirror(STAMP, true)
        blue_menu()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        tick()
        local st = Bot.remote_status()
        local function to_post()
            local g = 0
            while #q > 0 and g < 5000 and AgentLink.mirror_posting == nil do
                g = g + 1
                table.remove(q, 1)()
            end
            assert.is_not_nil(AgentLink.mirror_posting, "fixture: a post frame is queued")
        end
        to_post()
        local serial1 = AgentLink.mirror_posting
        q = {}
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
        assert.are.equal(
            0,
            AgentLink.stats.bot_decided or 0,
            "the first loss is not the bot's: " .. tostring(bot_told() and bot_told().reason)
        )
        assert.are.equal(1, AgentLink.stats.redone, "the capture was made again")
        assert.is_true(AgentLink.mirror_serial > serial1, "under a new serial")
        assert.is_table(AgentLink.mirror_pending, "a capture is under way again")
        -- the second capture's post frame is lost too: the built-in bot takes the decision
        to_post()
        q = {}
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
        assert.are.equal(1, AgentLink.stats.bot_decided, trail())
        assert.are.equal(1, AgentLink.stats.redone, "redone once only")
        local b = bot_told()
        assert.is_table(b, "the bridge is told")
        assert.are.equal(st.id, b.id)
        assert.are.equal("the snapshot post never went out", b.reason)
        assert.is_nil(AgentLink.mirror_posting)
    end)

    it("F2b. a poll reply's write-back frame is lost: the poll lane starts again", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/poll"), 200, {
            kind = "idle",
            writebacks = { { id = 999, serial = 999, wb = cursor_wb(2, 1) } },
        })
        q = {} -- the frame after the first write-back never comes
        local polls = #all("/poll")
        for _ = 1, 400 do
            AgentLink.pump()
            run_q(q)
        end
        assert.is_true(#all("/poll") > polls, "no poll for 400 pumps: the agent's answers never arrive: " .. trail())
    end)

    it("JC2. a lost write-back frame: the rest are applied, then the reply's answer, within the stall cap", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local serial = AgentLink.mirror_serial
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            code = "1",
            writebacks = {
                { id = st.id, serial = serial, wb = cursor_wb(2, 31) },
                { id = st.id, serial = serial, wb = cursor_wb(3, 32) },
            },
        })
        assert.are.equal(31, AgentView.J.cursor.player2, "fixture: the first applied inline")
        q = {}
        local polls = #all("/poll")
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
        assert.are.equal(32, AgentView.J.cursor.player2, "the second write-back applied before the answer")
        assert.are.equal(1, Bot._remote.answers, "the reply's answer was delivered")
        assert.is_true(#all("/poll") > polls, "the poll lane restarted: " .. trail())
    end)

    it(
        "JC3. a big poll reply whose decode frame is lost: read at once, the lane polls again (before the lane cap)",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local rec = the_rows()
            reply(last("/snapshot"), 200, rows_reply(st, rec))
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            stub(AgentLink, "INLINE_DECODE", 16)
            local real_async = AgentLink.decode_async
            stub(AgentLink, "decode_async", function(s)
                -- one step short: the reply needs a second frame
                local dec = real_async(s)
                local first = true
                return {
                    step = function()
                        if first then
                            first = false
                            return false
                        end
                        return dec.step()
                    end,
                }
            end)
            reply(last("/poll"), 200, '{"kind":"idle","agent_seen_s":3}')
            assert.is_true(AgentLink.poll_busy, "fixture: the decode waits for its frame")
            q = {}
            local polls = #all("/poll")
            assert.is_true(
                AgentLink.MIRROR_STALL_PUMPS + 2 < AgentLink.STALL_PUMPS,
                "fixture: the chain, not the lane cap"
            )
            for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
                AgentLink.pump()
            end
            assert.are.equal(3, AgentLink.agent_seen_s, "the reply was read")
            assert.is_true(#all("/poll") > polls, "a new poll: " .. trail())
        end
    )

    it("JC4. a back-off timer that never fires: the pump runs it (the poll lane is never left idle)", function()
        pair_mirror(STAMP, true)
        AgentLink._parked = {}
        local polls = #all("/poll")
        reply(last("/poll"), 500, "")
        assert.are.equal(polls, #all("/poll"), "fixture: the retry waits for its timer")
        AgentLink._parked = {} -- the timer is lost
        for _ = 1, AgentLink.BACKOFF_S[#AgentLink.BACKOFF_S] + AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
        assert.is_true(#all("/poll") > polls, "no poll after the lost back-off timer: " .. trail())
    end)

    it(
        "JC5 (m3). a lost frame AFTER the decision was shown: never the bot's; the parked answer is delivered",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local rec = the_rows()
            -- the agent's answer comes first and parks (its rows are on their way)
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
            assert.is_table(AgentLink.mirror_parked, "fixture: the answer parked")
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            reply(last("/snapshot"), 200, rows_reply(st, rec))
            local g = 0
            while #q > 0 and g < 50 and AgentLink.stats.mirrored == 0 do
                g = g + 1
                table.remove(q, 1)()
            end
            assert.are.equal(1, AgentLink.stats.mirrored, "fixture: shown")
            assert.are.equal(0, Bot._remote.answers, "fixture: the parked answer not yet delivered")
            q = {} -- the frames after SHOWN are lost
            for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
                AgentLink.pump()
            end
            assert.are.equal(0, AgentLink.stats.bot_decided or 0, "a shown decision handed to the bot")
            assert.is_nil(bot_told())
            assert.are.equal(1, Bot._remote.answers, "the parked answer was delivered")
            assert.is_nil(AgentLink.mirror_parked)
        end
    )

    it("JC6. a whole decision (capture, post, reply, a poll with a write-back) leaves no chain open", function()
        pair_mirror(STAMP, true)
        blue_menu()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        tick()
        run_q(q)
        local st = Bot.remote_status()
        local serial = AgentLink.mirror_serial
        local rec = the_rows()
        assert.are.same({}, chain_names(), "after the post")
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        run_q(q)
        assert.are.equal(1, AgentLink.stats.mirrored, "fixture: shown")
        reply(last("/poll"), 200, {
            kind = "idle",
            writebacks = { { id = st.id, serial = serial, wb = cursor_wb(2, 5) } },
        })
        run_q(q)
        assert.are.same({}, chain_names(), "a chain left open after its work: the watchdog would act on it later")
        -- (S178 round 7, K-E / C1: AL.reply_chain is gone; the registry above is the one record of an open reply)
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
        assert.are.equal(0, AgentLink.stats.stalls or 0)
        assert.are.equal(0, AgentLink.stats.bot_decided or 0)
    end)
end)
describe("REV6B F1 -- a refused decision's re-send (no rows pending) and an answer between reply steps", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "F1. the re-send's write-back, applied at reply step 2, is NOT taken back by an answer landing before step 4",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local rec = the_rows()
            reply(last("/snapshot"), 200, rows_reply(st, rec))
            assert.is_falsy(Bot._remote.cur.rows_pending, "fixture: rows installed")
            -- an answer the engine refuses (no such option): RM.refuse re-sends WITH the installed options
            local n_snap = #all("/snapshot")
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
            answer_open_delivered()
            tick()
            local snaps = all("/snapshot")
            assert.is_true(#snaps > n_snap, "fixture: the refusal was re-captured: " .. trail())
            local s2 = snaps[#snaps]
            assert.is_falsy(s2.data:find('"rows_pending"', 1, true))
            local st2 = Bot.remote_status()
            assert.are.equal(st.id, st2.id, "fixture: the same decision re-sent")
            local serial2 = AgentLink.mirror_serial
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            reply(s2, 200, rows_reply(st2, rec, serial2, '"AgentView.J.cursor.player2":' .. SN.graph_text(55)))
            -- run reply frames until its write-back is in (step 2)
            local g = 0
            while #q > 0 and g < 50 and AgentView.J.cursor.player2 ~= 55 do
                g = g + 1
                table.remove(q, 1)()
            end
            assert.are.equal(55, AgentView.J.cursor.player2, "fixture: the re-send's write-back applied")
            -- the agent answers the refused decision it was shown (a valid code), before the reply's last steps
            reply(last("/poll"), 200, { kind = "answer", id = st2.id, gen = st2.gen, code = "1" })
            tick() -- Bot's timer runs between the reply's frames (TTS: ticks and frames interleave)
            run_q(q)
            assert.is_true(Bot._remote.answers >= 1, "fixture: the answer was taken")
            assert.are.equal(
                55,
                AgentView.J.cursor.player2,
                "the write-back the agent's decision was built with was taken back"
            )
        end
    )

    it(
        "F1b. the agent's answer reaches the mod before the re-send's /snapshot reply: that reply's write-back is lost",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local rec = the_rows()
            reply(last("/snapshot"), 200, rows_reply(st, rec))
            local n_snap = #all("/snapshot")
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
            answer_open_delivered()
            tick()
            local snaps = all("/snapshot")
            assert.is_true(#snaps > n_snap, "fixture")
            local s2 = snaps[#snaps]
            local st2 = Bot.remote_status()
            local serial2 = AgentLink.mirror_serial
            -- the bridge showed the re-sent decision (built by the mirror, its journal cursor moved to 55); the agent's
            -- answer comes back on the poll lane first (L1's race), with the query write-back of that build
            reply(last("/poll"), 200, {
                kind = "answer",
                id = st2.id,
                gen = st2.gen,
                code = "1",
                writebacks = { { id = st2.id, serial = serial2, wb = cursor_wb(2, 66) } },
            })
            tick()
            reply(s2, 200, rows_reply(st2, rec, serial2, '"AgentView.J.cursor.player2":' .. SN.graph_text(55)))
            assert.is_true(Bot._remote.answers >= 1, "fixture: the answer was taken")
            assert.is_truthy(
                AgentView.J.cursor.player2 == 55 or AgentView.J.cursor.player2 == 66,
                "neither write-back of the decision the agent answered was applied: cursor "
                    .. tostring(AgentView.J.cursor.player2)
            )
        end
    )
end)

-- =========================================================================
-- (S178 round 6, part two) REVIEW6B J-D: later write-backs are undo-chained (m1, m2); the surviving mutants'
-- per-term cover (RC1 x2, HC_abort_no_bot, GB_bd_gen_ignored, HF_vm_not_posted)
-- =========================================================================
local function hits_wb(seq, n)
    return { v = 4, seq = seq, w = { ["Bot._sample_memo_hits"] = { root = n, tabs = {} } } }
end

describe("REV6B J-D -- later write-backs are taken back with the reply; per-term cover", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "JD1 (m1). a query's write-back that waited for the reply is taken back with it when the rows are refused",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local serial = AgentLink.mirror_serial
            local rec = the_rows()
            local hits0 = Bot._sample_memo_hits
            -- the query's write-back comes first (seq 2) and waits for the reply's own (seq 1)
            reply(
                last("/poll"),
                200,
                { kind = "idle", writebacks = { { id = st.id, serial = serial, wb = hits_wb(2, 4242) } } }
            )
            assert.are.equal(hits0, Bot._sample_memo_hits, "fixture: it waits")
            stub(Bot, "remote_set_options", function()
                return false, "refused for the spec"
            end)
            reply(
                last("/snapshot"),
                200,
                rows_reply(st, rec, serial, '"AgentView.J.cursor.player2":' .. SN.graph_text(11))
            )
            assert.are.equal(1, AgentLink.stats.bot_decided, "fixture: the rows were refused: " .. trail())
            assert.are.equal(hits0, Bot._sample_memo_hits, "the later write-back's key stayed in TTS's memory")
        end
    )

    it(
        "JD2 (m2). a poll write-back applied after the reply's own, before the rows install, is taken back too",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local serial = AgentLink.mirror_serial
            local rec = the_rows()
            local hits0 = Bot._sample_memo_hits
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            local refuse = false
            local real_set = Bot.remote_set_options
            stub(Bot, "remote_set_options", function(...)
                if refuse then
                    return false, "refused for the spec"
                end
                return real_set(...)
            end)
            reply(
                last("/snapshot"),
                200,
                rows_reply(st, rec, serial, '"AgentView.J.cursor.player2":' .. SN.graph_text(11))
            )
            local g = 0
            while #q > 0 and g < 50 and AgentView.J.cursor.player2 ~= 11 do
                g = g + 1
                table.remove(q, 1)()
            end
            assert.are.equal(11, AgentView.J.cursor.player2, "fixture: the reply's write-back is in (step 2)")
            assert.is_truthy(Bot._remote.cur.rows_pending, "fixture: the rows are not installed yet")
            reply(
                last("/poll"),
                200,
                { kind = "idle", writebacks = { { id = st.id, serial = serial, wb = hits_wb(2, 4343) } } }
            )
            assert.are.equal(4343, Bot._sample_memo_hits, "fixture: applied at once (the reply's own is in)")
            refuse = true
            run_q(q)
            assert.are.equal(1, AgentLink.stats.bot_decided, "fixture: the rows were refused: " .. trail())
            assert.are.equal(
                hits0,
                Bot._sample_memo_hits,
                "the query's key stayed in TTS's memory for the bot's decision"
            )
        end
    )

    it("JD3. after SHOWN a poll write-back is the decision's own (kept): nothing takes it back", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local serial = AgentLink.mirror_serial
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec, serial))
        assert.are.equal(1, AgentLink.stats.mirrored, "fixture: shown")
        reply(
            last("/poll"),
            200,
            { kind = "idle", writebacks = { { id = st.id, serial = serial, wb = hits_wb(2, 4444) } } }
        )
        assert.are.equal(4444, Bot._sample_memo_hits)
        assert.is_nil(AgentLink.mirror_cur.add_undo, "no undo hook after SHOWN")
    end)

    -- RC1's two checks, each alone: an answer taken while the capture runs (any path to Bot.remote_answer) makes
    -- the capture stale at its end (done) and at its post frame
    local function refused_resend()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        assert.is_falsy(Bot._remote.cur.rows_pending, "fixture: rows installed")
        return st
    end

    it("JD4 (RC1 done). an answer taken while the re-send's capture runs: the capture is never posted", function()
        local st = refused_resend()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        local n_snap = #all("/snapshot")
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
        assert.is_table(AgentLink.mirror_pending, "fixture: the re-send's capture runs")
        -- (the delivery takes frames: the decision stays in front meanwhile, as s178_r5 RC1's carried piece)
        stub(Bot, "_act", function() end)
        local ok = Bot.remote_answer(st.id, st.gen, { code = "1" })
        assert.is_true(ok, "fixture: the answer was taken")
        -- the capture's steps, but not its post frame: the done callback alone must see it
        local g = 0
        while #q > 0 and g < 5000 and AgentLink.mirror_pending ~= nil do
            g = g + 1
            table.remove(q, 1)()
        end
        assert.is_nil(AgentLink.mirror_posting, "the stale capture's post was scheduled")
        run_q(q)
        answer_open_delivered() -- the post lane free: a stale post queued behind the refusal's /delivered goes out
        run_q(q)
        local queued = 0
        for _, j in ipairs(AgentLink.queue) do
            queued = queued + ((j.route == "/snapshot") and 1 or 0)
        end
        assert.are.equal(n_snap, #all("/snapshot") + queued, trail())
    end)

    it("JD5 (RC1 post frame). an answer taken between the capture's end and its post frame: never posted", function()
        local st = refused_resend()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        local n_snap = #all("/snapshot")
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
        local g = 0
        while #q > 0 and g < 5000 and AgentLink.mirror_posting == nil do
            g = g + 1
            table.remove(q, 1)()
        end
        assert.is_not_nil(AgentLink.mirror_posting, "fixture: the post frame is queued")
        -- (the delivery takes frames: the decision stays in front meanwhile, as s178_r5 RC1's carried piece)
        stub(Bot, "_act", function() end)
        local ok = Bot.remote_answer(st.id, st.gen, { code = "1" })
        assert.is_true(ok, "fixture: the answer was taken")
        run_q(q)
        answer_open_delivered() -- the post lane free: a stale post queued behind the refusal's /delivered goes out
        run_q(q)
        local queued = 0
        for _, j in ipairs(AgentLink.queue) do
            queued = queued + ((j.route == "/snapshot") and 1 or 0)
        end
        assert.are.equal(n_snap, #all("/snapshot") + queued, trail())
    end)

    it("JD6 (HC abort). a re-send's reply stalls before SHOWN: the reply chain alone hands it to the bot", function()
        local st = refused_resend()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
        answer_open_delivered()
        local s2 = last("/snapshot")
        assert.is_table(s2, "fixture: the re-send was posted " .. trail())
        local st2 = Bot.remote_status()
        local rec = the_rows()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(s2, 200, rows_reply(st2, rec))
        q = {} -- the frame after the decode never comes
        -- (S178 round 7, REVIEW7B K-D) amended: the bot takes a SHOWN decision's re-send only when the state changed
        -- since its installed rows were built (a plan's earlier step resolved a decision meanwhile); with nothing
        -- changed it is kept (JD6b, spec/s178_r7_spec.lua K-D1)
        State._decision_resolve_count = (State._decision_resolve_count or 0) + 1
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
        assert.are.equal(1, AgentLink.stats.bot_decided, "the stalled re-send's reply: " .. trail())
        local b = bot_told()
        assert.are.equal("the reply stopped", b and b.reason)
    end)

    it("JD7 (GB). the bot's decision is matched by id AND generation", function()
        pair_mirror(STAMP, true)
        AgentLink.bot_decided = { id = 7, gen = 3, why = "the capture stopped" }
        AgentLink._deliver({ kind = "answer", id = 7, gen = 4, code = "1" })
        local d = delivered()
        local reason = d[#d] and d[#d].reason or ""
        assert.is_falsy(tostring(reason):find("built-in bot", 1, true), "another generation told the bot took it")
        AgentLink._deliver({ kind = "answer", id = 7, gen = 3, code = "1" })
        d = delivered()
        assert.is_truthy(tostring(d[#d].reason):find("built-in bot", 1, true), "fixture: the same id and generation")
    end)

    it("JD8 (HF). the mirror-off /decision body names this VM", function()
        pair_from_menu()
        blue_menu()
        tick()
        local dec = all("/decision")
        assert.is_true(#dec > 0, "fixture: a decision was posted " .. trail())
        assert.is_string(AgentLink.VM)
        assert.are.equal(AgentLink.VM, dec[#dec].body.vm)
    end)
end)

-- =========================================================================
-- (S178 round 6, part two) REVIEW6B J-F: the world facts are read frames after the freeze; an object in motion then
-- (a standee still gliding, a piece held) makes AgentLink take the capture again once
-- =========================================================================
describe("REV6B J-F -- a capture that met an object in motion is taken again once", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    local function world(moving)
        local o = {
            guid = "gT0001",
            getGUID = function()
                return "gT0001"
            end,
            getName = function()
                return "Boneclaw Raider"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 0 }
            end,
            isSmoothMoving = function()
                return moving.now
            end,
        }
        stub(_G, "getAllObjects", function()
            return { o }
        end)
        return o
    end

    it("JF1. moving at the scan: no post; a moment later the capture again, and a second one ships as it is", function()
        local moving = { now = true }
        world(moving)
        pair_mirror(STAMP, true)
        blue_menu()
        State.units.T.guid = "gT0001"
        AgentLink._parked = {}
        tick()
        assert.are.equal(0, #all("/snapshot"), "posted with an object in motion: " .. trail())
        assert.are.equal(1, AgentLink.stats.moving_redone)
        assert.is_not_nil(AgentLink.mirror_posting, "the rows stay the bridge's while it waits")
        tick(3)
        assert.are.equal(0, AgentLink.stats.bot_decided or 0, "handed to the bot while it waits")
        AgentLink.run_parked()
        assert.are.equal(1, #all("/snapshot"), "the second capture ships (still moving: once only) " .. trail())
        assert.are.equal(1, AgentLink.stats.moving_redone)
        assert.is_nil(last("/snapshot").data:find("moving", 1, true), "the flag never ships")
    end)

    it("JF2. settled by the second capture: it ships; nothing moving: no wait at all", function()
        local moving = { now = true }
        world(moving)
        pair_mirror(STAMP, true)
        blue_menu()
        State.units.T.guid = "gT0001"
        AgentLink._parked = {}
        tick()
        assert.are.equal(0, #all("/snapshot"))
        moving.now = false
        AgentLink.run_parked()
        assert.are.equal(1, #all("/snapshot"), trail())
        -- a decision with nothing in motion is posted at once
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
        assert.is_true(#all("/snapshot") >= 2, "the re-send posted at once: " .. trail())
        assert.are.equal(1, AgentLink.stats.moving_redone)
    end)

    it("JF3. the wait's timer lost: the pump runs it (a chain like any)", function()
        local moving = { now = true }
        world(moving)
        pair_mirror(STAMP, true)
        blue_menu()
        State.units.T.guid = "gT0001"
        AgentLink._parked = {}
        tick()
        AgentLink._parked = {}
        moving.now = false
        for _ = 1, AgentLink.MOVING_WAIT_S + AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
        assert.are.equal(1, #all("/snapshot"), trail())
    end)
end)

describe("REV6B J-C -- the registry's own guards (progress, a closed chain's late frame)", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "JC7. a capture that keeps advancing (a step every 3 pumps) for longer than the cap is never given up",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            stub(SN, "SLICE_ENTRIES", 5)
            tick()
            local pumps = 0
            while AgentLink.mirror_pending ~= nil and pumps < 2000 do
                pumps = pumps + 1
                AgentLink.pump()
                -- a step every third pump: slow, never stalled
                local fn = (pumps % 3 == 0) and table.remove(q, 1) or nil
                if fn then
                    fn()
                end
            end
            assert.is_true(
                pumps > AgentLink.MIRROR_STALL_PUMPS + 2,
                "fixture: the capture took longer than the cap " .. pumps
            )
            assert.are.equal(0, AgentLink.stats.bot_decided or 0, "an advancing capture was given up")
            run_q(q)
            assert.is_table(last("/snapshot"), trail())
        end
    )

    it("JC8. a lost write-back frame that comes after its chain completed does nothing (no second delivery)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local serial = AgentLink.mirror_serial
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            code = "1",
            writebacks = { { id = st.id, serial = serial, wb = cursor_wb(2, 31) } },
        })
        local held = q
        q = {}
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
        assert.are.equal(1, Bot._remote.answers, "fixture: the chain completed on its stall")
        local n_del = #delivered()
        for _, fn in ipairs(held) do
            fn() -- the frame TTS was late with
        end
        assert.are.equal(1, Bot._remote.answers)
        assert.are.equal(n_del, #delivered(), "the answer was delivered a second time")
    end)
end)

describe("REV6B J-D -- SHOWN in the write-back's own frame for a re-send", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("JD9. a re-send's reply: shown in step 2; an answer taken by another path at the next frame keeps it", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
        answer_open_delivered()
        local s2 = last("/snapshot")
        assert.is_table(s2, "fixture: the re-send was posted " .. trail())
        local st2 = Bot.remote_status()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(
            s2,
            200,
            rows_reply(st2, rec, AgentLink.mirror_serial, '"AgentView.J.cursor.player2":' .. SN.graph_text(44))
        )
        local g = 0
        while #q > 0 and g < 50 and AgentView.J.cursor.player2 ~= 44 do
            g = g + 1
            table.remove(q, 1)()
        end
        assert.are.equal(44, AgentView.J.cursor.player2, "fixture: step 2 ran")
        assert.are.equal(2, AgentLink.stats.mirrored, "SHOWN in the same frame as the write-back")
        -- an answer taken outside AL._deliver, then Bot's tick moves the decision on before the next frame
        assert.is_true((Bot.remote_answer(st2.id, st2.gen, { code = "1" })), "fixture: taken")
        tick()
        run_q(q)
        assert.are.equal(44, AgentView.J.cursor.player2, "the write-back the shown body was built with was taken back")
    end)
end)

-- =========================================================================
-- (S178 round 6, part three) the P1 probe game's loop: a refused answer's /delivered names the refusal count, so
-- the bridge reads the re-send posted frames later as that refusal (scripts/agent_bridge/tests/test_r6c.py), never
-- as the outcome of an answer the agent sent meanwhile
-- =========================================================================
describe("P1 -- a refused answer's /delivered names the item's refusal count", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("PT1. refused: the item's refusal count after it (1, then 2); accepted: no count", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        local n_snap = #all("/snapshot")
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
        local d = delivered()
        local b1 = d[#d]
        assert.is_false(b1.ok, "fixture: refused")
        assert.are.equal(1, b1.refusals, "the refusal count after the first refusal")
        assert.are.equal(1, Bot._remote.cur.refusals, "the item's own count")
        -- (S178 round 7, K-E / C5: it read ">= n_snap", which cannot fail) the re-send is under way: posted (the spec's
        -- frames run inline) or queued behind the ack
        local queued = 0
        for _, j in ipairs(AgentLink.queue) do
            queued = queued + ((j.route == "/snapshot" and not j.busy) and 1 or 0)
        end
        assert.are.equal(n_snap + 1, #all("/snapshot") + queued, "fixture: the re-send's snapshot " .. trail())
        answer_open_delivered()
        tick()
        local s2 = last("/snapshot")
        assert.is_table(s2, "fixture: the re-send was posted " .. trail())
        local st2 = Bot.remote_status()
        reply(s2, 200, rows_reply(st2, rec, AgentLink.mirror_serial))
        tick(3)
        reply(last("/poll"), 200, { kind = "answer", id = st2.id, gen = st2.gen, code = "98" })
        d = delivered()
        assert.is_false(d[#d].ok, "fixture: refused again")
        assert.are.equal(2, d[#d].refusals, "the second refusal's count")
        answer_open_delivered()
        tick()
        local s3 = last("/snapshot")
        assert.is_table(s3, "fixture: the second re-send " .. trail())
        reply(s3, 200, rows_reply(Bot.remote_status(), rec, AgentLink.mirror_serial))
        tick(3)
        reply(last("/poll"), 200, { kind = "answer", id = st2.id, gen = st2.gen, code = "1" })
        d = delivered()
        assert.is_true(d[#d].ok, "fixture: accepted " .. tostring(d[#d].reason))
        assert.is_nil(d[#d].refusals, "an accepted answer names no count")
    end)
end)
