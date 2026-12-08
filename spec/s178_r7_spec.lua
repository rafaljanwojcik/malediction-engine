-- luacheck: ignore
-- (S178 round 7) REVIEW7B's liveness repro L1 (ported from the reviewer's spec/zz_rev7b_liveness_spec.lua, red
-- before the fix) and the round-7 items' specs: K-A (the chain registry owns every busy mark), K-C (the answer
-- sequence number), K-D (a re-send's failure keeps a shown decision), K-E, K-F (cover).
-- Set-up copied from spec/s178_r5_spec.lua lines 1-437 (through the reviewer's copy).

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

-- =========================================================================
-- (S178 round 7) K-A (REVIEW7B L1): the busy marks a chain sets are its own, settled on every exit
-- =========================================================================

local function read_lines(path)
    local f = assert(io.open(path, "r"))
    local t = {}
    for l in f:lines() do
        t[#t + 1] = l
    end
    f:close()
    return t
end

---The enclosing module-level function of each line ("AL._poll", "<top>").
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

---A world of one standee whose isSmoothMoving reads `moving.now`.
local function moving_world(moving)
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

describe("REV7B L1 / K-A -- the chain registry owns every busy mark", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    ---The J-F moving wait under way (Blue's menu, the capture met a moving standee): returns `moving`.
    local function in_moving_wait()
        local moving = { now = true }
        moving_world(moving)
        pair_mirror(STAMP, true)
        blue_menu()
        State.units.T.guid = "gT0001"
        AgentLink._parked = {}
        tick()
        assert.are.equal(1, AgentLink.stats.moving_redone, "fixture: the capture waits")
        assert.is_not_nil(AgentLink.mirror_posting, "fixture: the rows are the bridge's")
        return moving
    end

    it(
        "L1. a lane stalls while the capture waits for a moving object: the decision still ends (post or bot)",
        function()
            local moving = in_moving_wait()
            moving.now = false
            -- the poll lane's request never called back (TTS gave none): the pump's stall rule fires during the wait
            assert.is_true(AgentLink.poll_busy, "fixture: a poll is in flight")
            AgentLink.ages.poll = AgentLink.STALL_PUMPS
            AgentLink.pump()
            -- the wait's timer fires now (or is lost: the pump runs it)
            AgentLink.run_parked()
            for _ = 1, AgentLink.MOVING_WAIT_S + AgentLink.MIRROR_STALL_PUMPS + 5 do
                AgentLink.pump()
                tick()
                AgentLink.run_parked()
            end
            local st = Bot.remote_status()
            local ended = #all("/snapshot") >= 1 or (AgentLink.stats.bot_decided or 0) >= 1
            assert.is_true(
                ended,
                "the decision waits forever: no snapshot posted, no bot; mirror_posting="
                    .. tostring(AgentLink.mirror_posting)
                    .. " rows_in_flight="
                    .. tostring(AgentLink._rows_in_flight(st.id))
                    .. " open chains="
                    .. tostring(#AgentLink.chains)
                    .. " "
                    .. trail()
            )
        end
    )

    it("K-A1. the moving wait ended by a generation bump: the capture is taken again at once, never the bot", function()
        local moving = in_moving_wait()
        moving.now = false
        local serial0 = AgentLink.mirror_serial
        AgentLink.ages.poll = AgentLink.STALL_PUMPS
        AgentLink.pump() -- AL._unstick: a new generation
        assert.are.equal(1, #all("/snapshot"), "the capture was taken again and posted: " .. trail())
        assert.is_true(AgentLink.mirror_serial > serial0, "under a new serial")
        assert.are.equal(AgentLink.mirror_serial, tonumber(last("/snapshot").data:match('"serial":(%d+)')))
        assert.are.equal(0, AgentLink.stats.bot_decided or 0)
        -- the old timer, firing late, does nothing (no second capture)
        AgentLink.run_parked()
        for _ = 1, AgentLink.MOVING_WAIT_S + AgentLink.MIRROR_STALL_PUMPS + 3 do
            AgentLink.pump()
            AgentLink.run_parked()
        end
        assert.are.equal(1, #all("/snapshot"), trail())
        assert.are.equal(0, AgentLink.stats.bot_decided or 0)
    end)

    it(
        "K-A2. a lost token during the moving wait: the wait ends with it (no mark left), the item is sent again",
        function()
            in_moving_wait()
            local st = Bot.remote_status()
            AgentLink._token_refused()
            assert.is_nil(AgentLink.mirror_posting, "a mark outlived its chain")
            assert.is_false(AgentLink._rows_in_flight(st.id))
            for _, c in ipairs(AgentLink.chains) do
                assert.is_nil(c.owns, "a chain still owns a mark: " .. c.name)
            end
            -- the next pairing's hello sends the decision again (a new capture)
            _G.onAgentCodeChanged(nil, "123456")
            _G.onAgentPair(nil)
            reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
            reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, mirror = { stamp = STAMP } })
            tick()
            assert.is_true(#all("/snapshot") >= 1, "the item was never sent again: " .. trail())
        end
    )

    it(
        "K-A2b. a lost token while a capture runs: the capture ends with it (its mark cleared, nothing posted)",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            tick()
            assert.is_table(AgentLink.mirror_pending, "fixture: the capture is under way")
            AgentLink._token_refused()
            assert.is_nil(AgentLink.mirror_pending, "the capture outlived the token")
            run_q(q)
            assert.are.equal(0, #all("/snapshot"), "the old capture was posted: " .. trail())
            for _, j in ipairs(AgentLink.queue) do
                assert.are_not.equal("/snapshot", j.route, "the old capture was queued")
            end
        end
    )

    it("K-A3. the registry: a mark is cleared at its chain's end on every exit, never a newer owner's", function()
        -- a stall
        local got = "none"
        AgentLink._chain("t_stall", function(held)
            got = held
        end, 1, { owns = { mirror_posting = 77 } })
        assert.are.equal(77, AgentLink.mirror_posting)
        for _ = 1, 3 do
            AgentLink._check_chains()
        end
        assert.are.equal(true, got)
        assert.is_nil(AgentLink.mirror_posting)
        -- a newer owner took the mark over: the older one's end leaves it, and says so
        local a = AgentLink._chain("t_a", function() end, 1, { owns = { mirror_posting = 1 } })
        local b = AgentLink._chain("t_b", function() end, 1, { owns = { mirror_posting = 2 } })
        assert.is_false(AgentLink._chain_end(a))
        assert.are.equal(2, AgentLink.mirror_posting)
        assert.is_true(AgentLink._chain_end(b))
        assert.is_nil(AgentLink.mirror_posting)
        -- a generation bump ends a chain bound to the old generation, clears its mark, then runs its outcome
        local h = { serial = 5 }
        local g = "none"
        local d = AgentLink._chain("t_gen", function() end, 50, {
            owns = { reply_hold = h },
            gen = AgentLink.gen,
            on_gen = function(held)
                g = { held = held, mark = AgentLink.reply_hold }
            end,
        })
        local keep = AgentLink._chain("t_nogen", function() end, 50)
        local settle = AgentLink._new_gen()
        assert.is_false(d.live)
        assert.is_nil(AgentLink.reply_hold)
        assert.are.equal("none", g, "the outcome waits for the caller")
        settle()
        assert.are.same({ held = true }, g)
        assert.is_true(keep.live, "a chain bound to no generation is not ended by a bump")
        AgentLink._chain_end(keep)
    end)

    it("K-A4. another lane stalls while a /snapshot is in flight: the capture made again once, then the bot", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        assert.are.equal(1, #all("/snapshot"), "fixture: the snapshot is in flight")
        assert.is_true(AgentLink.poll_busy, "fixture: a poll is in flight")
        AgentLink.ages.poll = AgentLink.STALL_PUMPS
        AgentLink.pump() -- the POLL lane passed its cap: AL._unstick
        assert.are.equal(2, #all("/snapshot"), "the capture was made again: " .. trail())
        assert.are.equal(0, AgentLink.stats.bot_decided or 0)
        assert.are.equal(1, AgentLink.stats.redone)
        -- a second loss: the bot, with its reason
        AgentLink.ages.poll = AgentLink.STALL_PUMPS
        AgentLink.pump()
        assert.are.equal(2, #all("/snapshot"), "once only")
        assert.are.equal(1, AgentLink.stats.bot_decided)
        assert.are.equal(st.id, bot_told().id)
        assert.are.equal("the bridge's build never answered", bot_told().reason)
    end)

    it("K-A0. census: the busy marks and AL.gen are written only by the registry", function()
        local lines = read_lines("lua/agent_link.lua")
        local fns = enclosing(lines)
        local flag_writers = { ["AL._chain"] = true, ["AL._chain_end"] = true, ["AL._reset_fields"] = true }
        local bad, seen = {}, { flags = 0, computed = 0, gen = 0 }
        for i, l in ipairs(lines) do
            local code = l:gsub("%-%-.*$", "") .. " "
            for _, f in ipairs(AgentLink.CHAIN_FLAGS) do
                for pos in code:gmatch("()AL%." .. f .. "[^%w_]") do
                    local rest = code:sub(pos + #("AL." .. f))
                    if rest:match("^%s*=[^=]") or rest:match("^%s*,[%w_%.%s,]*=[^=]") then
                        seen.flags = seen.flags + 1
                        if not flag_writers[fns[i]] then
                            bad[#bad + 1] = "line " .. i .. " (" .. fns[i] .. "): " .. l
                        end
                    end
                end
            end
            if code:match("AL%[[^%]]+%]%s*=[^=]") then
                seen.computed = seen.computed + 1
                if fns[i] ~= "AL._chain" and fns[i] ~= "AL._chain_end" then
                    bad[#bad + 1] = "line " .. i .. " (" .. fns[i] .. "): a computed write: " .. l
                end
            end
            if code:match("AL%.gen%s*=[^=]") or code:match("AL%.gen%s*,[%w_%.%s,]*=[^=]") then
                seen.gen = seen.gen + 1
                if fns[i] ~= "AL._new_gen" and not code:match("AL%.gen = 0") then
                    bad[#bad + 1] = "line " .. i .. " (" .. fns[i] .. "): AL.gen written outside AL._new_gen: " .. l
                end
            end
        end
        -- (no other module writes them)
        for _, path in ipairs({ "lua/bot.lua", "lua/agent_view.lua", "lua/agent_snapshot.lua", "lua/main.lua" }) do
            for i, l in ipairs(read_lines(path)) do
                local code = l:gsub("%-%-.*$", "") .. " "
                for _, f in ipairs(AgentLink.CHAIN_FLAGS) do
                    if code:match("AgentLink%." .. f .. "%s*=[^=]") then
                        bad[#bad + 1] = path .. ":" .. i .. ": " .. l
                    end
                end
            end
        end
        assert.is_true(seen.flags >= 3, "fixture: the census found the reset's writes (" .. seen.flags .. ")")
        assert.is_true(seen.computed >= 2, "fixture: the registry's own writes (" .. seen.computed .. ")")
        assert.is_true(seen.gen >= 2, "fixture: AL.gen's writes (" .. seen.gen .. ")")
        assert.are.same({}, bad, "a busy mark or the generation written outside the registry")
    end)
end)

-- =========================================================================
-- (S178 round 7) K-C (REVIEW7B R1) and L-B (REVIEW7A z1): the answer's sequence number, the VM on every post
-- =========================================================================

---Every body of `route` the mod posted or queued, in order.
local function bodies(route)
    local out = {}
    for _, r in ipairs(web.reqs) do
        if r.route == route then
            out[#out + 1] = r.body
        end
    end
    for _, j in ipairs(AgentLink.queue) do
        if j.route == route and not j.busy and type(j.body) == "table" then
            out[#out + 1] = j.body
        end
    end
    return out
end

describe("REV7B R1 / K-C, REV7A L-B -- the mod echoes the answer's number and names its VM", function()
    it("K-C1. mirror off: a refused answer's /delivered and its re-send both name the answer's number", function()
        pair_from_menu()
        blue_menu()
        tick()
        local st = Bot.remote_status()
        assert.are.equal(1, #bodies("/decision"), "fixture: the decision was posted")
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 7 })
        local ds = bodies("/delivered")
        assert.are.equal(1, #ds)
        assert.are.equal(7, ds[1].seq)
        assert.are.equal(st.gen, ds[1].gen)
        assert.is_false(ds[1].ok)
        local dec = bodies("/decision")
        local re = dec[#dec]
        assert.is_true(re.refused == true, "fixture: the re-send")
        assert.are.equal(7, re.answer_seq, "the re-send names the answer it refuses")
        -- the next answer (number 8) accepted: its ack names 8, nothing names 7 any more
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1", seq = 8 })
        ds = bodies("/delivered")
        assert.are.equal(8, ds[#ds].seq)
        assert.is_true(ds[#ds].ok)
    end)

    it("K-C2. a watch refusal and a re-raise name the DELIVERED answer's number; a first send names none", function()
        pair_from_menu()
        blue_menu()
        tick()
        local cur = Bot._remote.cur
        assert.is_nil(Bot._RM.packet(cur).answer_seq, "a first send refuses no answer")
        cur.last_seq = 11
        Bot._RM.refuse(cur, "the engine did nothing with it")
        assert.are.equal(11, Bot._RM.packet(cur).answer_seq)
        -- the payload carries it to the bridge (both builds: AgentView.payload reads the packet)
        local body = AgentView.payload(Bot._RM.packet(cur))
        assert.are.equal(11, body.answer_seq)
        -- accepted later: not refused, the field is gone
        cur.refused = false
        assert.is_nil(Bot._RM.packet(cur).answer_seq)
    end)

    it("K-C3. only a whole number 1..2^31 is echoed (never a string or anything else)", function()
        for _, v in ipairs({ "7", 1.5, 0, -3, 2 ^ 40, true }) do
            assert.is_nil(AgentLink.answer_seq(v), tostring(v))
        end
        assert.are.equal(5, AgentLink.answer_seq(5))
        pair_from_menu()
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = "7; DROP" })
        local ds = bodies("/delivered")
        assert.is_nil(ds[#ds].seq)
        assert.is_nil(Bot._remote.cur.last_seq)
        local dec = bodies("/decision")
        assert.is_nil(dec[#dec].answer_seq)
    end)

    it("L-B1. every post after the pairing names this Lua VM", function()
        pair_from_menu()
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 3 })
        AgentLink._query({ qid = 1, req = { op = "nope" } })
        answer_open_delivered()
        for _ = 1, 3 do
            local o = open()
            for _, r in ipairs(o) do
                if r.route ~= "/poll" then
                    reply(r, 200, { ok = true })
                end
            end
        end
        local seen = {}
        for _, r in ipairs(web.reqs) do
            if r.route ~= "/pair" and r.route ~= "/pair_request" then
                seen[r.route] = true
                assert.are.equal(AgentLink.VM, type(r.body) == "table" and r.body.vm or nil, tostring(r.route))
            end
        end
        for _, route in ipairs({ "/hello", "/poll", "/decision", "/delivered", "/query_result" }) do
            assert.is_true(seen[route] == true, "fixture: a " .. route .. " was posted: " .. trail())
        end
        assert.is_string(AgentLink.VM)
    end)
end)

-- =========================================================================
-- (S178 round 7) K-D (REVIEW7B D1): a re-send's failure never hands a SHOWN decision to the bot when nothing changed
-- =========================================================================
describe("REV7B D1 / K-D -- a shown decision's re-send that fails, nothing changed: the installed rows stay", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    ---Blue's menu shown (its rows installed from the bridge's reply), then an answer the engine refuses ("99"):
    ---its re-send's capture is under way with its frames queued in `q`.
    local function shown_then_refused()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        assert.is_falsy(Bot._remote.cur.rows_pending, "fixture: rows installed")
        local n_opts = #Bot._remote.cur.options
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 1 })
        assert.is_table(AgentLink.mirror_pending, "fixture: the re-send's capture runs")
        assert.is_true(AgentLink.mirror_wait and AgentLink.mirror_wait.resend == true, "fixture: a re-send")
        return st, q, n_opts
    end

    local function stall(q)
        for k = #q, 1, -1 do
            q[k] = nil -- the re-send's frames never come
        end
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
    end

    it("K-D1. the re-send's capture stops: kept (no bot, no /decided_by_bot), the next answer runs at once", function()
        local st, q, n_opts = shown_then_refused()
        stall(q)
        assert.are.equal(0, AgentLink.stats.bot_decided or 0, "a shown decision handed to the bot: " .. trail())
        assert.is_nil(bot_told())
        assert.are.equal(1, AgentLink.stats.resend_kept)
        assert.is_nil(AgentLink.mirror_wait)
        local cur = Bot._remote.cur
        assert.are.equal(st.id, cur and cur.id, "the decision stays open")
        assert.are.equal(n_opts, #cur.options, "its installed rows stay")
        assert.is_nil(Bot._remote.once, "the bot has not been handed it")
        -- the agent answers again (it read the refusal in its ack): delivered on the installed rows, not parked
        stub(Bot, "_act", function() end)
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1", seq = 2 })
        assert.is_nil(AgentLink.mirror_parked)
        assert.are.equal(1, Bot._remote.answers, "the answer ran")
    end)

    it("K-D2. an answer parked behind the failed re-send is delivered when it is kept", function()
        local st, q = shown_then_refused()
        stub(Bot, "_act", function() end)
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1", seq = 2 })
        assert.is_table(AgentLink.mirror_parked, "fixture: parked behind the re-send")
        stall(q)
        assert.is_nil(AgentLink.mirror_parked)
        assert.are.equal(1, Bot._remote.answers, "the parked answer ran on the installed rows")
        assert.are.equal(0, AgentLink.stats.bot_decided or 0)
        local ds = delivered()
        assert.is_true(ds[#ds].ok, "its ack: accepted")
        assert.are.equal(2, ds[#ds].seq)
    end)

    it(
        "K-D3. state changed since the rows were built (an answer carried out): the bot decides, with its reason",
        function()
            local _, q = shown_then_refused()
            Bot._remote.answers = Bot._remote.answers + 1 -- a plan's earlier step was carried out meanwhile
            stall(q)
            assert.are.equal(1, AgentLink.stats.bot_decided, trail())
            assert.are.equal("the capture stopped", bot_told() and bot_told().reason)
            assert.are.equal(0, AgentLink.stats.resend_kept or 0)
        end
    )

    it("K-D4. state changed (a decision resolved meanwhile): the bot decides (a first send: JC1, RB4)", function()
        local _, q = shown_then_refused()
        State._decision_resolve_count = (State._decision_resolve_count or 0) + 1
        stall(q)
        assert.are.equal(1, AgentLink.stats.bot_decided, trail())
        assert.are.equal(0, AgentLink.stats.resend_kept or 0)
    end)

    it("K-D5. after a hello the bridge holds nothing open: the re-send's failure is the bot's", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        assert.is_table(AgentLink.rows_stamp, "fixture: shown")
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        hello_again()
        assert.is_nil(AgentLink.rows_stamp)
        tick() -- the item is sent again (its rows installed: a re-send)
        assert.is_true(AgentLink.mirror_wait and AgentLink.mirror_wait.resend == true, "fixture: a re-send")
        stall(q)
        assert.are.equal(1, AgentLink.stats.bot_decided, trail())
    end)
end)

-- =========================================================================
-- (S178 round 7) K-E (coherence: C7) and K-F (cover: T1, T5, T13 and the other memos; T12 is s178_r6 P1c2)
-- =========================================================================
describe("REV7B K-E / K-F -- the snapshot's nil-copy table key, the memos' bounds, late timers", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "K-E1 (C7). a table key whose copy is nil (the other seat's record) drops its entry in both copy loops",
        function()
            card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("R", "player1", { 9, 1, 9 }, RAIDER)
            local base = SN.capture({ seat = "player2" })
            assert.is_string(base, "fixture: the capture works")
            local key = { pk = "player1", note = "zzOtherSeatKey" }
            -- the general loop: a Bot module table (its fields go through the field rule)
            local m7 = Bot._M7
            assert.is_table(m7, "fixture: a Bot module table")
            m7[key] = true
            local ok1, t1 = pcall(SN.capture, { seat = "player2" })
            m7[key] = nil
            assert.is_true(ok1 and type(t1) == "string", "the module table's loop failed on the key: " .. tostring(t1))
            assert.is_nil(t1:find("zzOtherSeatKey", 1, true))
            -- the fast path: a plain table of the bot's memory (no field rule)
            local hold = Bot._level_hits
            Bot._level_hits = { player2 = { [key] = 1, kept = 2 } }
            local ok2, t2 = pcall(SN.capture, { seat = "player2" })
            Bot._level_hits = hold
            assert.is_true(ok2 and type(t2) == "string", "the fast path failed on the key: " .. tostring(t2))
            assert.is_nil(t2:find("zzOtherSeatKey", 1, true))
        end
    )

    it("K-F1 (T13 and C6). the esc / number / address / path / string-test memos stay within their bounds", function()
        local saved = { SN.ESC_MEMO_MAX, SN.NUM_MEMO_MAX, SN.STR_MEMO_MAX }
        SN.ESC_MEMO_MAX, SN.NUM_MEMO_MAX, SN.STR_MEMO_MAX = 4, 4, 4
        local ok, err = pcall(function()
            for i = 1, 30 do
                local s = 'k"' .. i .. "\n"
                assert.are.equal((s:gsub('[%c"\\]', function(c)
                    return ({ ['"'] = '\\"', ["\n"] = "\\n" })[c] or string.format("\\u%04x", c:byte())
                end)), SN.esc(s))
                assert.are.equal(string.format("%d", 1000 + i), SN.num(1000 + i))
                assert.are.equal(i % 2 == 0, SN._has_addr((i % 2 == 0) and ("table: 0x" .. i) or ("x" .. i)))
                assert.are.same({ "A", "b" .. i }, SN._keys_of("A.b" .. i))
                assert.are.equal(
                    i,
                    SN._str_test("k", "s" .. i, function()
                        return i
                    end)
                )
                local m = SN._memo_counts()
                for name, n in pairs(m) do
                    assert.is_true(n <= 4, name .. " memo past its bound: " .. n)
                end
            end
        end)
        SN.ESC_MEMO_MAX, SN.NUM_MEMO_MAX, SN.STR_MEMO_MAX = saved[1], saved[2], saved[3]
        assert(ok, err)
    end)

    it("K-F2 (T1). a timer that fires after the pump ran it on its stall does nothing (one run)", function()
        local ran = 0
        local runs = {}
        stub(AgentLink, "_after", function(_, fn)
            runs[#runs + 1] = fn -- the timer's callback, late
        end)
        AgentLink._later("t_late", 1, function()
            ran = ran + 1
        end)
        for _ = 1, 1 + AgentLink.MIRROR_STALL_PUMPS + 3 do
            AgentLink._check_chains()
        end
        assert.are.equal(1, ran, "fixture: the pump ran the lost timer")
        for _, fn in ipairs(runs) do
            fn()
        end
        assert.are.equal(1, ran, "a late timer ran its function a second time (a second /hello, a second poll)")
    end)

    it("K-F3 (T5). a newer capture during the moving wait: the old wait's end leaves the newer post's mark", function()
        local moving = { now = true }
        moving_world(moving)
        pair_mirror(STAMP, true)
        blue_menu()
        State.units.T.guid = "gT0001"
        AgentLink._parked = {}
        tick()
        assert.are.equal(1, AgentLink.stats.moving_redone, "fixture: the wait")
        local timers = AgentLink._parked
        AgentLink._parked = {}
        moving.now = false
        -- a newer send of the item (a hello re-sends it): its capture's post frame is held
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        hello_again()
        tick()
        local g = 0
        while #q > 0 and g < 5000 and AgentLink.mirror_posting == nil do
            g = g + 1
            table.remove(q, 1)()
        end
        local s2 = AgentLink.mirror_posting
        assert.is_not_nil(s2, "fixture: the newer capture's post frame is queued")
        -- the old wait's timer fires now
        for _, fn in ipairs(timers) do
            fn()
        end
        assert.are.equal(s2, AgentLink.mirror_posting, "the old wait cleared (or replaced) the newer post's mark")
        local snaps = #all("/snapshot")
        run_q(q)
        assert.are.equal(snaps + 1, #all("/snapshot"), "the newer capture is posted once: " .. trail())
        assert.are.equal(0, AgentLink.stats.bot_decided or 0)
    end)
end)
