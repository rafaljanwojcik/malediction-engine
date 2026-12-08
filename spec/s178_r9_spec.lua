-- luacheck: ignore
-- S178 round 9: VERIFY9's repros and cover (ported from ..\mirror_review9\spec\zz_ver9_*_spec.lua: B1 watched RED
-- before the N-A fix) and the round's own specs (N-A, N-B, N-C). Set-up = spec/s178_r8_spec.lua lines 1-511.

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

do
    -- =========================================================================
    -- VERIFY9 item 3 (own differential, the link): Blue's capture runs; in the TEST run Red's hand-gated prompt is
    -- raised in front before the capture's first frame and resolved silently (no public line), in the CONTROL run it is
    -- not. Then the same reply and the same answer. EVERY byte that leaves TTS on the decision routes must be the same.
    -- =========================================================================
    local function leaves(text)
        local g = SN.decode(text)
        local out = {}
        local function walk(v, path, depth, onpath)
            if type(v) ~= "table" then
                out[path] = tostring(v)
                return
            end
            if v.r == nil or depth > 40 then
                local ks = {}
                for k in pairs(v) do
                    ks[#ks + 1] = tostring(k)
                end
                table.sort(ks)
                out[path] = "{" .. table.concat(ks, ",") .. "}"
                for k, x in pairs(v) do
                    if type(x) ~= "table" then
                        out[path .. "." .. tostring(k)] = tostring(x)
                    end
                end
                return
            end
            if onpath[v.r] then
                out[path] = "<cycle>"
                return
            end
            onpath[v.r] = true
            local t = g.tabs[v.r]
            out[path] = "<t>"
            for i = 1, #t[1] do
                local k = t[1][i]
                local kname = type(k) == "table" and ("<" .. (k.a or "t") .. ">") or tostring(k)
                walk(t[2][i], path .. "." .. kname, depth + 1, onpath)
            end
            onpath[v.r] = nil
        end
        for k, v in pairs(g.roots) do
            walk(v, k, 0, {})
        end
        return out
    end

    local function leaves_diff(a, b)
        local la, lb = leaves(a), leaves(b)
        local out = {}
        for p, v in pairs(la) do
            if lb[p] ~= v then
                out[#out + 1] = p .. "=" .. v .. "->" .. tostring(lb[p])
            end
        end
        for p, v in pairs(lb) do
            if la[p] == nil then
                out[#out + 1] = p .. "=nil->" .. v
            end
        end
        table.sort(out)
        return out
    end

    local function posted()
        local out = {}
        for _, r in ipairs(web.reqs) do
            if r.route ~= "/poll" and r.route ~= "/pair" and r.route ~= "/hello" then
                out[#out + 1] = r.route .. " " .. tostring(r.data)
            end
        end
        for _, j in ipairs(AgentLink.queue) do
            if j.route ~= "/poll" then
                out[#out + 1] = "queued "
                    .. j.route
                    .. " "
                    .. tostring(type(j.body) == "table" and AgentView.json(j.body) or j.body)
            end
        end
        return out
    end

    local function run(with_red, ty, after_reply)
        -- (round 9 port: a fixed clock. With the real one a capture's time budget cut its encode into 6 or 7 steps and
        -- a slow step added a capture.over_budget sample: the two controls' step counts differed now and then)
        stub(AgentLink, "_clock", function()
            return 1000
        end)
        AgentLink.mirror_serial = 0 -- (a fresh VM: the serial lives for the VM)
        Phases._flow_serial = 0
        State._game_epoch = 1
        pair_mirror(STAMP, true)
        AgentView.install("player2")
        blue_menu()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        tick()
        if with_red then
            local blue_d = State.pending_decision
            State.pending_decision = nil
            State.set_pending_decision({
                type = ty,
                player_key = "player1",
                context = { unit_id = "R", card_name = SECRET_HAND },
                callback = function() end,
            })
            run_q(q)
            State.resolve_decision("decline")
            State.pending_decision = blue_d
            tick()
        end
        run_q(q)
        local st = Bot.remote_status()
        local s = last("/snapshot")
        assert.is_table(s, "fixture: a /snapshot " .. trail())
        local rec = the_rows()
        reply(s, 200, rows_reply(st, rec, tonumber(s.data:match('"serial":(%d+)'))))
        run_q(q)
        if after_reply then
            after_reply(st, q)
        end
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 1 })
        run_q(q)
        answer_open_delivered()
        run_q(q)
        local out = posted()
        local stats = {}
        for k, v in pairs(AgentLink.stats) do
            stats[#stats + 1] = k .. "=" .. tostring(v)
        end
        table.sort(stats)
        return out, AgentLink.perf_report(), stats
    end

    describe("VER9 item 3 -- the bytes that leave TTS do not depend on Red's silent prompt", function()
        local real_code
        before_each(function()
            real_code = SN.CODE
            SN.CODE = STAMP
            State.bot_players = {}
        end)
        after_each(function()
            SN.CODE = real_code
        end)
        for _, ty in ipairs({ "swift_reaction", "proactive_swift_window", "convoke_fallen", "deploy_equip_select" }) do
            it("B1 (" .. ty .. ") the posted bodies, in order", function()
                local function fresh()
                    AgentLink.reset()
                    AgentLink._parked = {}
                    for i = #saved, 1, -1 do
                        saved[i].tbl[saved[i].key] = saved[i].val
                    end
                    saved = {}
                    Bot.stop()
                    State.set_bot_driving(false)
                    Bot._remote_reset()
                    State.init()
                    Events.restore(PRISTINE_EVENTS)
                    EffectRegistry.reset()
                    Engagement.reset()
                    Actions.reset()
                    State.current_phase = "action"
                    State.round = 2
                    State.bot_players = {}
                    State.remote_players = {}
                    install_web()
                    AgentLink.reset()
                    AgentLink._parked = {}
                    stub(_G, "printToAll", function() end)
                    stub(_G.UI, "setAttribute", function() end)
                end
                run(false, ty)
                fresh()
                local a, perf_a = run(false, ty)
                fresh()
                local b, perf_b = run(true, ty)
                fresh()
                local c, perf_c = run(false, ty)
                -- the VM token and the game id are per run: normalise them
                local function split(list)
                    local heads, snaps = {}, {}
                    for i, x in ipairs(list) do
                        x = x:gsub('"vm":"[^"]*"', '"vm":"V"'):gsub('"game_id":"[^"]*"', '"game_id":"G"')
                        local h, s = x:match('^(%S*%s?/snapshot .-"snapshot":)(.*)}$')
                        if h then
                            heads[i] = h
                            snaps[i] = s
                        else
                            heads[i] = x
                        end
                    end
                    return heads, snaps
                end
                local ha, sa = split(a)
                local hb, sb = split(b)
                local hc, sc = split(c)
                local J = "\n"
                assert.are.equal(table.concat(ha, J), table.concat(hc, J), "fixture: two control runs' heads differ")
                assert.are.equal(
                    table.concat(ha, J),
                    table.concat(hb, J),
                    "the posts' heads (route, id, gen, serial, acks) differ"
                )
                for i, s in pairs(sa) do
                    local noise = {}
                    for _, x in ipairs(leaves_diff(s, sc[i])) do
                        noise[x:match("^(.-)=")] = true
                    end
                    local d = {}
                    for _, x in ipairs(leaves_diff(s, sb[i])) do
                        local p0 = x:match("^(.-)=")
                        if not noise[p0] then
                            d[#d + 1] = x
                        end
                    end
                    assert.are.equal(
                        "",
                        table.concat(d, " ; "),
                        "snapshot " .. i .. " differs (beyond two controls' noise)"
                    )
                end
                -- the /bye report: the step counts
                local function counts(rep)
                    local out = {}
                    for line in rep:gmatch("[^\n]+") do
                        out[#out + 1] = line:match("^(%S+ n=%d+)")
                    end
                    table.sort(out)
                    return table.concat(out, " | ")
                end
                assert.are.equal(counts(perf_a), counts(perf_c), "fixture: the controls' step counts differ")
                assert.are.equal(counts(perf_a), counts(perf_b), "the /bye step counts tell Red's prompt")
            end)
        end
    end)

    -- =========================================================================
    -- S178 round 9, N-A (VERIFY9 MINOR-1): a capture step that found the capture stale (another prompt in front: the
    -- other seat's silent hand-gated window) did no work; its timing sample is never counted, so the /bye step counts
    -- never tell that another prompt was in front. A stale capture's REAL work steps (function-index slices, before the
    -- index is ready) are counted: the same slices are run once in either game, so the counts agree (NA2).
    -- =========================================================================
    ---run(), with Red's prompt raised after `red_after` frames of the capture (0: before its first frame) and,
    ---with `reset_index`, the function-name index not ready when the capture starts (its first steps build it).
    local function run9(with_red, ty, red_after, reset_index)
        -- (fixed clocks: the real one cuts a capture's encode by time, and a slow step adds a capture.over_budget sample
        -- to one run only; the timers' own clock counts its reads)
        stub(AgentLink, "_clock", function()
            return 1000
        end)
        if not rawget(AgentLink, "_r9_clocked") then
            local n9 = 0
            stub(AgentLink, "perf_clock", function()
                n9 = n9 + 1
                return n9 * 0.001
            end)
        end
        AgentLink.mirror_serial = 0
        Phases._flow_serial = 0
        State._game_epoch = 1
        pair_mirror(STAMP, true)
        AgentView.install("player2")
        blue_menu()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        if reset_index then
            SN.reset_fn_index()
        end
        tick()
        if with_red then
            if red_after > 0 then
                run_q(q, red_after)
            end
            local blue_d = State.pending_decision
            State.pending_decision = nil
            State.set_pending_decision({
                type = ty,
                player_key = "player1",
                context = { unit_id = "R", card_name = SECRET_HAND },
                callback = function() end,
            })
            run_q(q)
            State.resolve_decision("decline")
            State.pending_decision = blue_d
            tick()
        end
        run_q(q)
        local st = Bot.remote_status()
        local s = last("/snapshot")
        assert.is_table(s, "fixture: a /snapshot " .. trail())
        local rec = the_rows()
        reply(s, 200, rows_reply(st, rec, tonumber(s.data:match('"serial":(%d+)'))))
        run_q(q)
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 1 })
        run_q(q)
        answer_open_delivered()
        run_q(q)
        SN.prepare()
        return AgentLink.perf_report()
    end

    local function step_counts(rep)
        local out = {}
        for line in rep:gmatch("[^\n]+") do
            out[#out + 1] = line:match("^(%S+ n=%d+)")
        end
        table.sort(out)
        return table.concat(out, " | ")
    end

    local function capture_lines(rep)
        local out = {}
        for line in rep:gmatch("[^\n]+") do
            if line:match("^capture%.") then
                out[#out + 1] = line
            end
        end
        table.sort(out)
        return table.concat(out, "\n")
    end

    describe("R9 N-A -- a stale capture's no-work step is never in the /bye step counts", function()
        local real_code
        before_each(function()
            real_code = SN.CODE
            SN.CODE = STAMP
            State.bot_players = {}
        end)
        after_each(function()
            SN.CODE = real_code
            SN.prepare()
        end)
        local function fresh()
            AgentLink.reset()
            AgentLink._parked = {}
            for i = #saved, 1, -1 do
                saved[i].tbl[saved[i].key] = saved[i].val
            end
            saved = {}
            Bot.stop()
            State.set_bot_driving(false)
            Bot._remote_reset()
            State.init()
            Events.restore(PRISTINE_EVENTS)
            EffectRegistry.reset()
            Engagement.reset()
            Actions.reset()
            State.current_phase = "action"
            State.round = 2
            State.bot_players = {}
            State.remote_players = {}
            install_web()
            AgentLink.reset()
            AgentLink._parked = {}
            stub(_G, "printToAll", function() end)
            stub(_G.UI, "setAttribute", function() end)
        end

        for _, k in ipairs({ 1, 3 }) do
            it(
                "NA2 (" .. k .. " frames) the index not ready: Red's prompt after the capture built part of it",
                function()
                    run9(false, "swift_reaction", 0, true)
                    fresh()
                    local a = run9(false, "swift_reaction", 0, true)
                    fresh()
                    local b = run9(true, "swift_reaction", k, true)
                    fresh()
                    local c = run9(false, "swift_reaction", 0, true)
                    assert.are.equal(step_counts(a), step_counts(c), "fixture: the controls' step counts differ")
                    local ci = a:match("capture%.index n=(%d+)")
                    assert.is_truthy(
                        ci and tonumber(ci) > k + 1,
                        "fixture: the capture builds the index over frames: " .. a
                    )
                    assert.are.equal(step_counts(a), step_counts(b), "the /bye step counts tell Red's prompt")
                end
            )
        end

        it("NA1 a capture that is not stale: its capture.* timings unchanged (a fixed clock: every value)", function()
            local n = 0
            local function clocked(with_red)
                n = 0
                stub(AgentLink, "perf_clock", function()
                    n = n + 1
                    return n * 0.001
                end)
                stub(AgentLink, "_r9_clocked", true)
                return run9(with_red, "swift_reaction", 0, false)
            end
            clocked(false)
            fresh()
            local a = clocked(false)
            -- (recorded on the round-8 tree, before the N-A change: the same steps, the same clock reads)
            local want = os.getenv("R9_PRINT") and ""
                or [[
capture.encode n=6 total=6ms avg=1.00ms max=1ms worst: 1 action_choose_action, 1 action_choose_action, 1 action_choose_action, 1 action_choose_action, 1 action_choose_action
capture.finish n=6 total=6ms avg=1.00ms max=1ms worst: 1 action_choose_action, 1 action_choose_action, 1 action_choose_action, 1 action_choose_action, 1 action_choose_action
capture.frames n=2 total=14ms avg=7.00ms max=7ms worst: 7 action_choose_action, 7 action_choose_action
capture.freeze n=2 total=2ms avg=1.00ms max=1ms worst: 1 action_choose_action, 1 action_choose_action]]
            if os.getenv("R9_PRINT") then
                print("\n[R9 NA1]\n" .. capture_lines(a) .. "\n[/R9 NA1] clock reads " .. n)
            end
            assert.are.equal(want, capture_lines(a))
        end)
    end)
end

do
    -- =========================================================================
    -- VERIFY9 item 2 (own repros): the "take" write-back of AgentView.private.<seat> and the "clear" of known_top
    -- =========================================================================
    local A = "[private player2] MIND HARVEST: you look at the enemy's hand, R2 (1 card): Healing Light"
    local B = "[private player2] WARDING INSIGHT: the top card of your deck is Diehard"
    local P1 = "[private player1] HUNTER'S SENSE: Red's own look"

    local function wb_of(path, value, seq)
        return '{"v":4,"seq":' .. (seq or 1) .. ',"w":{"' .. path .. '":' .. SN.graph_text(value) .. "}}"
    end

    describe("VER9 M-A -- a hostile or buggy take can remove nothing but told lines TTS holds", function()
        local private0, kt0
        before_each(function()
            private0, kt0 = AgentView.private, AgentView.known_top
            blue_menu()
        end)
        after_each(function()
            AgentView.private, AgentView.known_top = private0, kt0
            SN._last = nil
        end)

        local function tts(list1, list2)
            AgentView.private = { player1 = list1 or { P1 }, player2 = list2 or { A, B } }
        end

        it("T1 non-string, sparse, keyed, oversize: refused whole; nothing removed", function()
            local bad = {
                { 5 },
                { A, 7 },
                { [1] = A, [3] = B },
                { [0] = A, [1] = B },
                { [1] = A, x = B },
                { [1] = A, [2.5] = B },
                { { A } },
                { true },
            }
            for i, v in ipairs(bad) do
                tts()
                local ok = SN.apply_writeback(wb_of("AgentView.private.player2", v), "player2", { seq = 0, taken = {} })
                assert.is_false(ok, "bad value " .. i .. " accepted")
                assert.are.same({ A, B }, AgentView.private.player2, "bad value " .. i .. " removed something")
            end
            -- a list longer than the shape allows
            local long = {}
            for i = 1, 1100 do
                long[i] = A
            end
            tts(nil, { A })
            assert.is_false((SN.apply_writeback(wb_of("AgentView.private.player2", long), "player2", { seq = 0 })))
            assert.are.same({ A }, AgentView.private.player2)
        end)

        it("T2 a duplicate told line TTS holds once: refused whole (never a second removal)", function()
            tts(nil, { A, B })
            local led = {}
            local ok =
                SN.apply_writeback(wb_of("AgentView.private.player2", { A, A }), "player2", { seq = 0, taken = led })
            assert.is_false(ok)
            assert.are.same({ A, B }, AgentView.private.player2)
            assert.is_nil(led["AgentView.private.player2"], "the ledger moved on a refusal")
        end)

        it("T3 another seat's private list, or the whole table: no write-back may touch it", function()
            tts()
            assert.is_false((SN.apply_writeback(wb_of("AgentView.private.player1", { P1 }), "player2", { seq = 0 })))
            assert.are.same({ P1 }, AgentView.private.player1)
            assert.is_false((SN.apply_writeback(wb_of("AgentView.private", { player2 = {} }), "player2", { seq = 0 })))
            assert.are.same({ A, B }, AgentView.private.player2)
            -- seat player1's own path, asked by a write-back for seat player2: not writable
            assert.is_false(
                (SN.apply_writeback(wb_of("AgentView.private.player1", { P1 }), "player2", { seq = 0, taken = {} }))
            )
            assert.are.same({ P1 }, AgentView.private.player1)
        end)

        it("T4 all or nothing: a good take beside a refused path writes nothing and moves no ledger", function()
            tts()
            local led = {}
            local text = '{"v":4,"seq":1,"w":{"AgentView.private.player2":'
                .. SN.graph_text({ A })
                .. ',"AgentView.known_top.player1":'
                .. SN.graph_text({ card = "Diehard" })
                .. "}}"
            assert.is_false((SN.apply_writeback(text, "player2", { seq = 0, taken = led })))
            assert.are.same({ A, B }, AgentView.private.player2)
            assert.is_nil(led["AgentView.private.player2"])
        end)

        it("T5 cumulative + a line TTS appended since with the SAME text: a correct mirror never removes it", function()
            -- capture ships {A}; the reply's write-back took A; TTS then notes an identical line (a second look, same
            -- round, same hand) before the query's cumulative write-back arrives
            tts(nil, { A })
            local led = {}
            assert.is_true(
                (SN.apply_writeback(wb_of("AgentView.private.player2", { A }, 1), "player2", { seq = 0, taken = led }))
            )
            assert.are.same({}, AgentView.private.player2)
            table.insert(AgentView.private.player2, A)
            assert.is_true(
                (SN.apply_writeback(wb_of("AgentView.private.player2", { A }, 2), "player2", { seq = 1, taken = led }))
            )
            assert.are.same({ A }, AgentView.private.player2, "the newer identical line was taken as told")
        end)

        it("T6 undo of a cumulative pair: both commits undone in reverse give TTS's list back exactly", function()
            tts(nil, { B, A })
            local led = {}
            local ok1, _, _, _, c1 = SN.apply_writeback(
                wb_of("AgentView.private.player2", { A }, 1),
                "player2",
                { seq = 0, prepare = true, taken = led }
            )
            assert.is_true(ok1)
            local u1 = c1()
            local ok2, _, _, _, c2 = SN.apply_writeback(
                wb_of("AgentView.private.player2", { A, B }, 2),
                "player2",
                { seq = 1, prepare = true, taken = led }
            )
            assert.is_true(ok2)
            local u2 = c2()
            assert.are.same({}, AgentView.private.player2)
            u2()
            u1()
            assert.are.same({ B, A }, AgentView.private.player2)
            assert.are.equal(0, led["AgentView.private.player2"][A])
            assert.are.equal(0, led["AgentView.private.player2"][B])
        end)

        it("T7 known_top 'clear': never a set, for either seat; a clear forgets only the named seat's", function()
            local e = { card = "Diehard", round = 2, deck_n = 1, played0 = 0, piles0 = 0, shuffles0 = 0, by = "x" }
            for _, pk in ipairs({ "player1", "player2" }) do
                AgentView.known_top = {}
                assert.is_false((SN.apply_writeback(wb_of("AgentView.known_top." .. pk, e), "player2", { seq = 0 })))
                assert.is_nil(AgentView.known_top[pk], "a set was accepted for " .. pk)
                assert.is_false(
                    (SN.apply_writeback(wb_of("AgentView.known_top." .. pk, "Diehard"), "player2", { seq = 0 }))
                )
                assert.is_false((SN.apply_writeback(wb_of("AgentView.known_top." .. pk, {}), "player2", { seq = 0 })))
                assert.is_nil(AgentView.known_top[pk])
            end
            AgentView.known_top = { player1 = e, player2 = e }
            -- (round 9, N-B: a clear names the entry it forgets; the bare marker of round 8 names none and is refused)
            local clear = wb_of("AgentView.known_top.player1", { forget = e })
            local ok, why = SN.apply_writeback(clear, "player2", { seq = 0 })
            assert.is_true(ok, tostring(why))
            assert.is_nil(AgentView.known_top.player1)
            assert.are.equal(e, AgentView.known_top.player2, "the other entry was touched")
            -- the whole map is not a path
            assert.is_false(
                (
                    SN.apply_writeback(
                        '{"v":4,"seq":1,"w":{"AgentView.known_top":{"root":{"z":1},"tabs":[]}}}',
                        "player2",
                        { seq = 0 }
                    )
                )
            )
            assert.are.equal(e, AgentView.known_top.player2)
        end)
    end)

    describe(
        "VER9 M-A -- told once through the link: reply, a query's write-back, a refused answer, the re-send",
        function()
            local real_code, private0
            before_each(function()
                real_code = SN.CODE
                SN.CODE = STAMP
                private0 = AgentView.private
            end)
            after_each(function()
                SN.CODE = real_code
                AgentView.private = private0
            end)

            it("L1 the line leaves TTS once; the re-send after a refusal ships only the later line", function()
                pair_mirror(STAMP, true)
                blue_menu()
                AgentView.private = AgentView.private or {}
                AgentView.private.player2 = { A }
                AgentView.private.player1 = { P1 }
                tick()
                local st = Bot.remote_status()
                local s1 = last("/snapshot")
                assert.is_table(s1, "fixture: the first capture posted " .. trail())
                assert.is_truthy(s1.data:find(A, 1, true), "fixture: the line ships in the first capture")
                assert.is_nil(s1.data:find(P1, 1, true), "Red's private line shipped")
                local serial1 = AgentLink.mirror_serial
                local rec = the_rows()
                local wtext = '"AgentView.private.player2":' .. SN.graph_text({ A })
                reply(s1, 200, rows_reply(st, rec, serial1, wtext))
                assert.are.same({}, AgentView.private.player2, "the reply's take did not remove the line")
                -- (the decoded form of the cumulative take, built by the mod's own decoder)
                local cum = AgentLink.decode('{"v":4,"seq":2,"w":{' .. wtext .. "}}")
                local okc = AgentLink._apply_writeback(st.id, serial1, cum)
                assert.is_true(okc, "the cumulative take was refused: " .. tostring(AgentLink.last_wb_refusal))
                -- TTS notes a later private line, then the agent's answer is refused
                table.insert(AgentView.private.player2, B)
                local p = last("/poll")
                if p then
                    reply(p, 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 1 })
                end
                answer_open_delivered()
                local snaps = all("/snapshot")
                local s2 = snaps[#snaps]
                assert.is_true(s2 ~= s1, "fixture: a re-send capture was posted " .. trail())
                assert.is_nil(s2.data:find(A, 1, true), "the told line shipped again")
                assert.is_truthy(s2.data:find(B, 1, true), "the later line did not ship")
                assert.is_true(AgentLink.mirror_serial == serial1 + 1, "the re-send's serial skipped or reused")
            end)
        end
    )

    describe("VER9 M-G -- a live tried key is never dropped", function()
        local saved_tried
        before_each(function()
            saved_tried = Bot._tried
        end)
        after_each(function()
            Bot._tried = saved_tried
            State.current_activation = nil
        end)
        it(
            "G1 a live own skill, a live grant of another unit's own skill and a skill held at a level: all kept",
            function()
                card_unit("C", "player2", { 4, 1, 0 }, "Soulwhisperer") -- Curse
                card_unit("C2", "player2", { 8, 1, 0 }, "Soulwhisperer")
                State.current_activation = { unit_id = "C", ap = 2 }
                -- C2's Curse registered at level 0 by an effect (a level that reads falsy in no Lua, but test it)
                local names = {
                    ["skill:Curse@1"] = true,
                    ["skill:Curse@nil"] = true,
                    ["granted_skill:C2:Curse@2"] = true,
                    ["granted_skill:C:Curse@1"] = true,
                }
                local wb = '{"v":4,"seq":1,"w":{"Bot._tried":'
                    .. SN.graph_text({ unit_id = "C", names = names })
                    .. "}}"
                local ok, why = SN.apply_writeback(wb, "player2", {})
                assert.is_true(ok, tostring(why))
                local got = {}
                for k in pairs(Bot._tried.names) do
                    got[#got + 1] = k
                end
                table.sort(got)
                assert.are.same(
                    { "granted_skill:C2:Curse@2", "granted_skill:C:Curse@1", "skill:Curse@1", "skill:Curse@nil" },
                    got
                )
            end
        )
        it("G2 a stale key beside a key of another activation's unit: refused whole (the unit check first)", function()
            card_unit("C", "player2", { 4, 1, 0 }, "Soulwhisperer")
            State.current_activation = { unit_id = "C", ap = 2 }
            Bot._tried = nil
            local wb = '{"v":4,"seq":1,"w":{"Bot._tried":'
                .. SN.graph_text({ unit_id = "OTHER", names = { ["skill:Heal@1"] = true } })
                .. "}}"
            assert.is_false((SN.apply_writeback(wb, "player2", {})))
            assert.is_nil(Bot._tried)
        end)
    end)

    describe("VER9 M-A -- a reply that goes no further gives the told line back", function()
        local real_code, private0
        before_each(function()
            real_code = SN.CODE
            SN.CODE = STAMP
            private0 = AgentView.private
        end)
        after_each(function()
            SN.CODE = real_code
            AgentView.private = private0
        end)

        it(
            "L2 rows that do not install: the bot decides, the take is undone, the next capture ships the line",
            function()
                pair_mirror(STAMP, true)
                blue_menu()
                AgentView.private = AgentView.private or {}
                AgentView.private.player2 = { B, A }
                AgentView.private.player1 = { P1 }
                tick()
                local st = Bot.remote_status()
                local s1 = last("/snapshot")
                assert.is_table(s1, "fixture: posted " .. trail())
                local wtext = '"AgentView.private.player2":' .. SN.graph_text({ A })
                -- rows that cannot install: an empty list (a row count out of range)
                local body = '{"ok":true,"id":'
                    .. st.id
                    .. ',"serial":'
                    .. AgentLink.mirror_serial
                    .. ',"writeback":{"v":4,"seq":1,"w":{'
                    .. wtext
                    .. '},"rows":'
                    .. SN.graph_text({})
                    .. "}}"
                reply(s1, 200, body)
                assert.is_table(bot_told(), "fixture: the bot took it " .. trail())
                assert.are.same(
                    { B, A },
                    AgentView.private.player2,
                    "the take was not undone (or undone to another place)"
                )
                assert.are.same({ P1 }, AgentView.private.player1)
            end
        )
    end)
end

do
    -- =========================================================================
    -- VERIFY9 (own differential, item 3): the built-in bot opponent (Red, player1, a DRIVEN bot seat) is asked its
    -- proactive swift window SILENTLY at Blue's quiet point (SpellsSwift.offer_proactive_window -> Bot._proactive_hook)
    -- only when its hand holds a castable swift. Two games that differ ONLY in Red's hidden hand card (a swift the bot
    -- declines vs a unit card), same hand count, same deck: Blue's (the agent seat's) capture must be identical byte for
    -- byte. Any difference is the hidden hand leaking through a shipped memory.
    -- =========================================================================

    local function leaves(text)
        local g = SN.decode(text)
        local out = {}
        local function walk(v, path, depth, onpath)
            if type(v) ~= "table" then
                out[path] = tostring(v)
                return
            end
            if v.r == nil or depth > 40 then
                local ks = {}
                for k in pairs(v) do
                    ks[#ks + 1] = tostring(k)
                end
                table.sort(ks)
                out[path] = "{" .. table.concat(ks, ",") .. "}"
                for k, x in pairs(v) do
                    if type(x) ~= "table" then
                        out[path .. "." .. tostring(k)] = tostring(x)
                    end
                end
                return
            end
            if onpath[v.r] then
                out[path] = "<cycle>"
                return
            end
            onpath[v.r] = true
            local t = g.tabs[v.r]
            out[path] = "<t>"
            for i = 1, #t[1] do
                local k = t[1][i]
                local kname = type(k) == "table" and ("<" .. (k.a or "t") .. ">") or tostring(k)
                walk(t[2][i], path .. "." .. kname, depth + 1, onpath)
            end
            onpath[v.r] = nil
        end
        for k, v in pairs(g.roots) do
            walk(v, k, 0, {})
        end
        return out
    end

    local function leaves_diff(a, b)
        local la, lb = leaves(a), leaves(b)
        local out = {}
        for p, v in pairs(la) do
            if lb[p] ~= v then
                out[#out + 1] = p .. "=" .. v .. "->" .. tostring(lb[p])
            end
        end
        for p, v in pairs(lb) do
            if la[p] == nil then
                out[#out + 1] = p .. "=nil->" .. v
            end
        end
        table.sort(out)
        return out
    end

    ---Blue's menu raised by the engine with Red (a driven bot seat at `lvl`) holding `red_hand`; Blue's capture.
    local function blue_capture(red_hand, lvl, extra)
        State.bot_players = { player1 = true, player2 = true }
        State.remote_players = { player2 = true }
        Bot._levels = {}
        Bot.set_level("player1", lvl)
        Bot.set_level("player2", "hard")
        Bot._running = true
        State.set_bot_driving(true)
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER, 5)
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER, 4)
        card_unit("R2", "player1", { -20, 1, -20 }, RAIDER, 3)
        State.players.player1.hand = { red_hand }
        State.players.player1.deck = { SECRET_DECK, SECRET_DECK }
        State.players.player1.echo = 12
        State.players.player2.echo = 5
        if extra then
            extra()
        end
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        State.active_player = "player2"
        State.initiative = "player2"
        Engagement.update()
        local res = Actions.begin_activation("T")
        assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
        Phases._prompt_action()
        local d = State.pending_decision
        if not (d and d.type == "action_choose_action" and d.player_key == "player2") then
            return nil, "no Blue menu (" .. tostring(d and d.type) .. ")"
        end
        if State.players.player1.hand[1] ~= red_hand then
            return nil, "Red cast it (public)"
        end
        Bot._remote.cur = { id = 1, pk = "player2", item = { pk = "player2", decision = d }, decision = d }
        local text = SN.capture({ seat = "player2", settle = false })
        Bot._running = false
        State.set_bot_driving(false)
        return text
    end

    local function reset_world()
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
        State.current_phase = "action"
        State.round = 2
        Bot._remote_reset()
        if Bot.eval_reset then
            Bot.eval_reset()
        end
        Bot._last_sample = nil
        Bot._sample_memo_hits = 0
        Bot._cast_plan = nil
        Bot._tried = nil
        State._decision_resolve_count = 0
    end

    describe("VER9 H-PROACTIVE -- Red's silent proactive swift window leaves no trace in Blue's capture", function()
        local real_code
        before_each(function()
            real_code = SN.CODE
            SN.CODE = STAMP
        end)
        after_each(function()
            SN.CODE = real_code
            Bot._running = false
        end)
        local swifts = {}
        for name, c in pairs(CARD_DB) do
            if type(c) == "table" and c.card_type == "swift" and Spells.DEFINITIONS[name] then
                swifts[#swifts + 1] = name
            end
        end
        table.sort(swifts)
        for _, lvl in ipairs({ "easy", "normal", "hard" }) do
            it("P (" .. lvl .. "): every swift Red declines silently", function()
                local found, tested, skipped = {}, 0, {}
                for _, sw in ipairs(swifts) do
                    reset_world()
                    local base = blue_capture(RAIDER, lvl)
                    assert(base, "fixture: the baseline menu")
                    reset_world()
                    local offered = 0
                    local real = SpellsSwift.offer_proactive_window
                    SpellsSwift.offer_proactive_window = function(...)
                        if #SpellsSwift.proactive_window_swifts("player1") > 0 then
                            offered = offered + 1
                        end
                        return real(...)
                    end
                    local got, why = blue_capture(sw, lvl)
                    SpellsSwift.offer_proactive_window = real
                    reset_world()
                    local base2 = blue_capture(RAIDER, lvl)
                    if not got then
                        skipped[#skipped + 1] = sw .. ":" .. tostring(why)
                    elseif offered > 0 then
                        tested = tested + 1
                        -- noise: what differs between two identical baselines (monotonic counters of a reset)
                        local noise = {}
                        for _, x in ipairs(leaves_diff(base, base2)) do
                            noise[x:match("^(.-)=")] = true
                        end
                        local d = {}
                        for _, x in ipairs(leaves_diff(base, got)) do
                            if not noise[x:match("^(.-)=")] then
                                d[#d + 1] = x
                            end
                        end
                        for _, x in ipairs(leaves_diff(got, base2)) do
                            if not noise[x:match("^(.-)=")] then
                                d[#d + 1] = "(vs 2nd) " .. x
                            end
                        end
                        if #d > 0 then
                            found[#found + 1] = sw .. " => " .. table.concat(d, " ; "):sub(1, 900)
                        end
                    end
                end
                print(
                    string.format(
                        "\n[VER9 P %s] swifts offered and declined: %d; skipped: %s",
                        lvl,
                        tested,
                        table.concat(skipped, ", "):sub(1, 400)
                    )
                )
                assert.is_true(tested > 0, "fixture: no swift was ever offered")
                assert.are.equal("", table.concat(found, "\n"), "Red's hidden swift left a trace in Blue's capture")
            end)
        end
    end)

    describe("VER9 H-REACT -- Red's silent swift reaction (declined) leaves no trace in Blue's capture", function()
        local real_code
        before_each(function()
            real_code = SN.CODE
            SN.CODE = STAMP
        end)
        after_each(function()
            SN.CODE = real_code
            Bot._running = false
        end)
        local swifts = {}
        for name, c in pairs(CARD_DB) do
            if type(c) == "table" and c.card_type == "swift" and Spells.DEFINITIONS[name] then
                swifts[#swifts + 1] = name
            end
        end
        table.sort(swifts)
        local WT = {
            "attack_declared",
            "hit_scored",
            "damage_about_to_be_dealt",
            "damage_suffered",
            "action_resolved",
            "after_attack_roll",
            "ally_lethal_damage",
            "enemy_defeated",
            "spell_play",
            "enemy_activation_start",
            "action_phase_any",
        }
        local function ctx_for()
            return {
                attacker_id = "T",
                target_id = "R",
                unit_id = "T",
                defender_id = "R",
                player_key = "player2",
                attacker_owner = "player2",
                target_owner = "player1",
                owner = "player2",
                amount = 3,
                damage = 3,
                card_name = "Healing Light",
                caster = "player2",
                caster_key = "player2",
                action = "attack",
                attack_type = "melee",
                source_id = "T",
            }
        end
        for _, lvl in ipairs({ "normal", "hard" }) do
            it("R (" .. lvl .. "): every window x swift Red is asked about and declines", function()
                local found, tested, asked_total = {}, 0, 0
                for _, wt in ipairs(WT) do
                    for _, sw in ipairs(swifts) do
                        local function run(hand)
                            reset_world()
                            local asked = 0
                            local real = SpellsSwift.bot_reaction_chooser
                            local text = nil
                            local ok = pcall(blue_capture, hand, lvl, nil)
                            if not ok then
                                return nil, 0
                            end
                            -- blue_capture captured already; now open the window and capture again
                            Bot._running = true
                            State.set_bot_driving(true)
                            SpellsSwift.bot_reaction_chooser = function(pk, c)
                                if
                                    type(c) == "table"
                                    and type(c.available_swifts) == "table"
                                    and #c.available_swifts > 0
                                then
                                    asked = asked + 1
                                end
                                return real(pk, c)
                            end
                            local d0 = State.pending_decision
                            pcall(SpellsSwift.check_timing_window, wt, ctx_for(), function() end)
                            SpellsSwift.bot_reaction_chooser = real
                            if State.pending_decision ~= d0 or State.players.player1.hand[1] ~= hand then
                                Bot._running = false
                                State.set_bot_driving(false)
                                return nil, -1
                            end
                            text = SN.capture({ seat = "player2", settle = false })
                            Bot._running = false
                            State.set_bot_driving(false)
                            return text, asked
                        end
                        local base = run(RAIDER)
                        local got, asked = run(sw)
                        local base2 = run(RAIDER)
                        if base and got and base2 and asked > 0 then
                            tested = tested + 1
                            asked_total = asked_total + asked
                            local noise = {}
                            for _, x in ipairs(leaves_diff(base, base2)) do
                                noise[x:match("^(.-)=")] = true
                            end
                            local d = {}
                            for _, x in ipairs(leaves_diff(base, got)) do
                                if not noise[x:match("^(.-)=")] then
                                    d[#d + 1] = x
                                end
                            end
                            if #d > 0 then
                                found[#found + 1] = wt .. "/" .. sw .. " => " .. table.concat(d, " ; "):sub(1, 700)
                            end
                        end
                    end
                end
                print(
                    string.format(
                        "\n[VER9 R %s] window x swift asked and declined: %d (asks %d)",
                        lvl,
                        tested,
                        asked_total
                    )
                )
                assert.is_true(tested > 0, "fixture: Red was never asked")
                assert.are.equal("", table.concat(found, "\n"), "Red's hidden reaction left a trace")
            end)
        end
    end)
end

do
    -- =========================================================================
    -- VERIFY9 item 5a: after the point tie-break, the row an answer code k executes is the row the agent saw as k --
    -- the local build (AV.rows "local") and the mirror's rows travelled as data (AV.recipes -> AV.rows_from_data)
    -- =========================================================================
    describe("VER9 5a -- code k executes the row shown as k (both builds)", function()
        it("S1 three move rows of one label in six orders", function()
            local d = blue_menu()
            local item = { pk = "player2", decision = d, kind = "decision" }
            local rows0 = {
                { label = "move", value = { action = "move", destination = { 3.1, 1.1, -8.6 } } },
                { label = "move", value = { action = "move", destination = { -1.4, 1.1, -8.4 } } },
                { label = "move", value = { action = "move", destination = { 2.1, 1.1, -8.1 } } },
                { label = "move", value = { action = "move", destination = { 2.1, 1.1, -9.5 } } },
            }
            local seen = nil
            for _, order in ipairs({ { 1, 2, 3, 4 }, { 4, 3, 2, 1 }, { 2, 4, 1, 3 }, { 3, 1, 4, 2 } }) do
                local list = {}
                for i, k in ipairs(order) do
                    list[i] = rows0[k]
                end
                stub(AgentView, "bot_answers", function()
                    return list
                end)
                local rows = AgentView.rows(item, "local")
                local full = AgentView.cur.full
                local sig = {}
                for k, o in ipairs(full) do
                    local r = rows[k]
                    if o.label == "move" then
                        local dest = r.value and r.value.destination
                        assert.is_table(dest, "row " .. k .. " has no destination")
                        assert.are.equal(tonumber(o.x), dest[1], "local: code " .. k .. " runs another point (x)")
                        assert.are.equal(tonumber(o.z), dest[3], "local: code " .. k .. " runs another point (z)")
                        sig[#sig + 1] = k .. "@" .. dest[1] .. "," .. dest[3]
                    end
                end
                -- the mirror's rows, as data, rebuilt in TTS
                local recs = AgentView.recipes()
                assert.is_table(recs, "fixture: the rows travel")
                local back = AgentView.rows_from_data(item, SN.decode_value and recs or recs, "player2")
                for k, o in ipairs(full) do
                    if o.label == "move" then
                        local dest = back[k].value and back[k].value.destination
                        assert.are.equal(tonumber(o.x), dest[1], "data: code " .. k .. " runs another point")
                        assert.are.equal(tonumber(o.z), dest[3], "data: code " .. k .. " runs another point")
                    end
                end
                local s = table.concat(sig, " ")
                assert.is_true(#sig == 4, "fixture: four move rows " .. s)
                seen = seen or s
                assert.are.equal(seen, s, "the codes moved with the bot's order")
            end
        end)
    end)
end

-- =========================================================================
-- S178 round 9, N-B (VERIFY9 MINOR-2): a known_top "clear" names the entry the mirror forgot (the record's own
-- fields: card, round, deck_n, played0, piles0, shuffles0, by); TTS clears only when its CURRENT entry is that one.
-- A mismatch (TTS noted another entry since, or holds none: the reply's own clear already applied and a query's
-- cumulative write-back names it again) is a no-op, never a refusal of the reply.
-- =========================================================================
describe("R9 N-B -- known_top: a clear forgets only the entry it names", function()
    local kt0, played0
    before_each(function()
        kt0, played0 = AgentView.known_top, AgentView.played
    end)
    after_each(function()
        AgentView.known_top, AgentView.played = kt0, played0
        SN._last = nil
    end)
    local function entry(over)
        local e = {
            card = "Healing Light",
            round = 2,
            deck_n = 1,
            played0 = 0,
            piles0 = 0,
            shuffles0 = 0,
            by = "Molech's Augury",
        }
        for k, v in pairs(over or {}) do
            e[k] = v
        end
        return e
    end
    local function forget_wb(pk, value, seq)
        return '{"v":4,"seq":'
            .. (seq or 1)
            .. ',"w":{"AgentView.known_top.'
            .. pk
            .. '":'
            .. SN.graph_text(value)
            .. "}}"
    end
    ---The mirror's own write-back after its build forgot player1's entry (KT1's set-up).
    local function mirror_forgets(e)
        blue_menu()
        AgentView.known_top = { player1 = e or entry() }
        AgentView.played = { player1 = {}, player2 = {} }
        local g = SN.decode(SN.capture({ seat = "player2" }))
        SN._last = { g = g, built = {}, vals = {} }
        SN.wb_begin()
        AgentView.played.player1["Healing Light"] = 1
        AgentView.known_cards("player2")
        assert.is_nil(AgentView.known_top.player1, "fixture: the build forgot it")
        local wb = SN.writeback()
        SN._last = nil
        assert.is_string(wb, "fixture: a write-back")
        return wb
    end

    it("NB1 the mirror's clear names the entry it forgot; TTS holding that entry forgets it", function()
        local wb = mirror_forgets()
        local d = SN.decode(wb)
        local g = d.w["AgentView.known_top.player1"]
        assert.is_table(g, "the clear travelled")
        local v = SN._decode4(g, "player2", nil, false)
        assert.is_table(v, "the clear is a bare marker: it names no entry")
        assert.is_table(v.forget, "the clear names no entry")
        assert.are.same(entry(), v.forget, "the clear names another entry")
        AgentView.known_top = { player1 = entry(), player2 = entry({ card = "Diehard" }) }
        local p2 = AgentView.known_top.player2
        local ok, why = SN.apply_writeback(wb, "player2", { seq = 0 })
        assert.is_true(ok, tostring(why))
        assert.is_nil(AgentView.known_top.player1)
        assert.are.equal(p2, AgentView.known_top.player2, "the other seat's entry was touched")
    end)

    it("NB2 TTS noted another entry since: the mirror's clear is a no-op (accepted, the newer entry kept)", function()
        local wb = mirror_forgets()
        local newer = entry({ card = "Diehard", round = 3 })
        AgentView.known_top = { player1 = newer }
        local ok, why = SN.apply_writeback(wb, "player2", { seq = 0 })
        assert.is_true(ok, "a mismatch refused the write-back: " .. tostring(why))
        assert.are.equal(newer, AgentView.known_top.player1, "the clear wiped the entry TTS holds now")
    end)

    it("NB2b each identifying field alone decides: an entry that differs in only that field is kept", function()
        local other = {
            card = "Diehard",
            round = 3,
            deck_n = 2,
            played0 = 1,
            piles0 = 1,
            shuffles0 = 1,
            by = "Ark's Vision",
        }
        for f, x in pairs(other) do
            local live = entry({ [f] = x })
            AgentView.known_top = { player1 = live }
            local ok, why = SN.apply_writeback(forget_wb("player1", { forget = entry() }), "player2", { seq = 0 })
            assert.is_true(ok, f .. ": refused: " .. tostring(why))
            assert.are.equal(live, AgentView.known_top.player1, f .. ": an entry of another " .. f .. " was cleared")
        end
        -- a field the named entry lacks but TTS's entry has (or the other way round) is a difference too
        local live = entry()
        AgentView.known_top = { player1 = live }
        local named = entry()
        named.by = nil
        assert.is_true((SN.apply_writeback(forget_wb("player1", { forget = named }), "player2", { seq = 0 })))
        assert.are.equal(live, AgentView.known_top.player1, "a missing field matched")
        -- control: the same entry, every field equal: cleared
        assert.is_true((SN.apply_writeback(forget_wb("player1", { forget = entry() }), "player2", { seq = 0 })))
        assert.is_nil(AgentView.known_top.player1)
    end)

    it(
        "NB2c cumulative: the reply's clear, then a query's write-back naming it again (TTS holds none): no-op",
        function()
            AgentView.known_top = { player1 = entry() }
            local ok1 = SN.apply_writeback(forget_wb("player1", { forget = entry() }, 1), "player2", { seq = 0 })
            assert.is_true(ok1)
            assert.is_nil(AgentView.known_top.player1)
            local ok2, why = SN.apply_writeback(forget_wb("player1", { forget = entry() }, 2), "player2", { seq = 1 })
            assert.is_true(ok2, "the cumulative write-back was refused: " .. tostring(why))
            assert.is_nil(AgentView.known_top.player1)
        end
    )

    it("NB3 undo: the forgotten entry comes back (the same table); a newer one TTS noted meanwhile stays", function()
        local e = entry()
        AgentView.known_top = { player1 = e }
        local ok, _, _, _, commit =
            SN.apply_writeback(forget_wb("player1", { forget = entry() }), "player2", { seq = 0, prepare = true })
        assert.is_true(ok)
        assert.are.equal(e, AgentView.known_top.player1, "prepare wrote")
        local undo = commit()
        assert.is_nil(AgentView.known_top.player1)
        undo()
        assert.are.equal(e, AgentView.known_top.player1, "the undo did not restore the entry")
        -- TTS noted a newer entry after the commit: the undo keeps it
        local _, _, _, _, commit2 =
            SN.apply_writeback(forget_wb("player1", { forget = entry() }), "player2", { seq = 0, prepare = true })
        local undo2 = commit2()
        local newer = entry({ card = "Diehard" })
        AgentView.known_top.player1 = newer
        undo2()
        assert.are.equal(newer, AgentView.known_top.player1, "the undo overwrote a newer entry")
        -- TTS noted a newer entry between the check and the commit: the commit keeps it (and its undo too)
        AgentView.known_top = { player1 = entry() }
        local _, _, _, _, commit3 =
            SN.apply_writeback(forget_wb("player1", { forget = entry() }), "player2", { seq = 0, prepare = true })
        local newer3 = entry({ round = 5 })
        AgentView.known_top.player1 = newer3
        local undo3 = commit3()
        assert.are.equal(newer3, AgentView.known_top.player1, "the commit wiped an entry noted after the check")
        undo3()
        assert.are.equal(newer3, AgentView.known_top.player1)
        -- a mismatch: nothing to undo
        local keep = entry({ card = "Diehard" })
        AgentView.known_top = { player1 = keep }
        local _, _, _, _, commit4 =
            SN.apply_writeback(forget_wb("player1", { forget = entry() }), "player2", { seq = 0, prepare = true })
        local undo4 = commit4()
        assert.are.equal(keep, AgentView.known_top.player1)
        AgentView.known_top.player1 = nil
        undo4()
        assert.is_nil(AgentView.known_top.player1, "a mismatch's undo wrote an entry")
    end)

    it("NB4 hostile shapes: refused whole, nothing written (beside a good path too)", function()
        local long = string.rep("x", 5000)
        local bad = {
            { "a bare marker (names no entry)", '{"root":{"z":1},"tabs":[]}' },
            { "a set (a record)", entry() },
            { "a string", "Healing Light" },
            { "a number", 5 },
            { "a boolean", true },
            { "an empty table", {} },
            { "forget names nothing", { forget = {} } },
            { "forget without a card", { forget = { round = 2, deck_n = 1 } } },
            { "forget: a number card", { forget = entry({ card = 5 }) } },
            { "forget: a string round", { forget = entry({ round = "2" }) } },
            { "forget: a fractional count", { forget = entry({ deck_n = 1.5 }) } },
            { "forget: a negative count", { forget = entry({ piles0 = -1 }) } },
            { "forget: an unknown field", { forget = entry({ extra = 1 }) } },
            { "forget: a nested card", { forget = entry({ card = { "Healing Light" } }) } },
            { "forget: a card too long", { forget = entry({ card = long }) } },
            { "a key beside forget", { forget = entry(), more = 1 } },
            { "forget a string", { forget = "Healing Light" } },
            { "forget a list", { forget = { "Healing Light" } } },
        }
        for _, b in ipairs(bad) do
            local e = entry()
            AgentView.known_top = { player1 = e }
            local g = type(b[2]) == "string" and b[2]:sub(1, 1) == "{" and b[2] or SN.graph_text(b[2])
            local text = '{"v":4,"seq":1,"w":{"AgentView.known_top.player1":' .. g .. "}}"
            local ok = SN.apply_writeback(text, "player2", { seq = 0 })
            assert.is_false(ok, b[1] .. ": accepted")
            assert.are.equal(e, AgentView.known_top.player1, b[1] .. ": the entry was touched")
            -- beside a good clear of the other seat's entry: all or nothing
            local e2 = entry({ card = "Diehard" })
            AgentView.known_top = { player1 = e, player2 = e2 }
            local both = '{"v":4,"seq":1,"w":{"AgentView.known_top.player1":'
                .. g
                .. ',"AgentView.known_top.player2":'
                .. SN.graph_text({ forget = entry({ card = "Diehard" }) })
                .. "}}"
            assert.is_false((SN.apply_writeback(both, "player2", { seq = 0 })), b[1] .. ": accepted beside")
            assert.are.equal(e2, AgentView.known_top.player2, b[1] .. ": the good path was written")
        end
        -- control: the good clear alone is accepted
        AgentView.known_top = { player2 = entry({ card = "Diehard" }) }
        local ok, why =
            SN.apply_writeback(forget_wb("player2", { forget = entry({ card = "Diehard" }) }), "player2", { seq = 0 })
        assert.is_true(ok, tostring(why))
        assert.is_nil(AgentView.known_top.player2)
    end)

    it("NB5 through the link: a reply whose clear mismatches still installs its rows (not the bot)", function()
        local real_code = SN.CODE
        SN.CODE = STAMP
        pair_mirror(STAMP, true)
        blue_menu()
        local newer = entry({ card = "Diehard" })
        AgentView.known_top = { player1 = newer }
        tick()
        local st = Bot.remote_status()
        local s1 = last("/snapshot")
        assert.is_table(s1, "fixture: posted " .. trail())
        local rec = the_rows()
        local wtext = '"AgentView.known_top.player1":' .. SN.graph_text({ forget = entry() })
        reply(s1, 200, rows_reply(st, rec, AgentLink.mirror_serial, wtext))
        SN.CODE = real_code
        assert.is_nil(bot_told(), "the mismatch handed the decision to the bot " .. trail())
        assert.are.equal(newer, AgentView.known_top.player1)
        assert.are.equal(1, AgentLink.stats.mirrored, "the reply was not shown " .. trail())
    end)
end)

-- =========================================================================
-- S178 round 9, N-C: the final sort of AB.options. MV2 pins the direction of the point tie-break (VERIFY9 survivors
-- M16 / M17: rows with a point before rows without; x, then z, ascending). MV3: rows of one kind and label with no
-- point and no bot index (the engine's own lists: answers, stages, claims, targets) tied and took the input order
-- (Lua's sort is not stable: MoonSharp and LuaJIT may differ); they now order by their own content.
-- =========================================================================
describe("R9 N-C -- the options' final order is fixed by the rows themselves", function()
    it("MV2 one label at fixed points and one without: (0,9) (1,2) (1,5) then the row with no point", function()
        local d = blue_menu()
        local rows = {
            { label = "move", value = { action = "move", destination = { 1.0, 1.1, 5.0 } } },
            { label = "move", value = { action = "move", destination = { 1.0, 1.1, 2.0 } } },
            { label = "move", value = { action = "move" } },
            { label = "move", value = { action = "move", destination = { 0.0, 1.1, 9.0 } } },
        }
        for _, order in ipairs({ { 1, 2, 3, 4 }, { 4, 3, 2, 1 }, { 3, 1, 4, 2 } }) do
            local list = {}
            for i, k in ipairs(order) do
                list[i] = rows[k]
            end
            stub(AgentView, "bot_answers", function()
                return list
            end)
            local ok, opts = pcall(AgentView.options, { pk = "player2", decision = d, kind = "decision" })
            assert(ok, tostring(opts))
            local pts = {}
            for _, o in ipairs(opts) do
                if o.label == "move" then
                    pts[#pts + 1] = (o.x and string.format("%g,%g", tonumber(o.x), tonumber(o.z))) or "-"
                end
            end
            assert.are.equal("0,9 1,2 1,5 -", table.concat(pts, " "), "order " .. table.concat(order, ""))
        end
    end)

    it(
        "MV3 rows of one kind and label with no point and no index: one order whatever the engine's list order",
        function()
            blue_menu()
            local names = { "Diehard", "Healing Light", "Boneclaw Raider" }
            local seen = nil
            for _, order in ipairs({ { 1, 2, 3 }, { 3, 2, 1 }, { 2, 3, 1 }, { 1, 3, 2 } }) do
                local opts_in = {}
                for i, k in ipairs(order) do
                    opts_in[i] = { label = "pick one", name = names[k] }
                end
                local d = { type = "r9_pick_test", player_key = "player2", context = { options = opts_in } }
                stub(AgentView, "bot_answers", function()
                    return {}
                end)
                local ok, opts = pcall(AgentView.options, { pk = "player2", decision = d, kind = "decision" })
                assert(ok, tostring(opts))
                local sig = {}
                for _, o in ipairs(opts) do
                    if o.label == "pick one" then
                        assert.is_nil(o.i, "fixture: an engine row (no bot index)")
                        sig[#sig + 1] = o.code .. "=" .. tostring(o.send and o.send.card_name)
                    end
                end
                -- code k runs the row shown as k: the local rows and the mirror's rows as data (rebuilt in TTS)
                local item = { pk = "player2", decision = d, kind = "decision" }
                local rows = AgentView.rows(item, "local")
                local full = AgentView.cur.full
                local recs = AgentView.recipes()
                assert.is_table(recs, "fixture: the rows travel")
                local back = AgentView.rows_from_data(item, recs, "player2")
                local n = 0
                for k, o in ipairs(full) do
                    if o.label == "pick one" then
                        n = n + 1
                        assert.are.same(o.send, rows[k].value, "local: code " .. k .. " runs another row")
                        assert.are.same(o.send, back[k].value, "data: code " .. k .. " runs another row")
                    end
                end
                assert.are.equal(3, n, "fixture: the rows' own list")
                local s = table.concat(sig, " ")
                assert.are.equal(3, #sig, "fixture: three rows of one label: " .. s)
                seen = seen or s
                assert.are.equal(seen, s, "the codes moved with the engine's list order")
            end
            -- (the direction, pinned: the rows' own text ascending; here their card names)
            assert.are.equal("1=Boneclaw Raider 2=Diehard 3=Healing Light", seen)
        end
    )
end)
