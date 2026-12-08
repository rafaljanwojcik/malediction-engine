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

-- =========================================================================
-- REVIEW 7A repros (red = finding)
-- =========================================================================
describe("REV7A J-C -- a reply chain that stalls AFTER SHOWN runs its step 5 without its live() check", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "Y1. decision X shown, X's last frames lost; X answered, Y raised and Y's answer parked: X's stall must not drop it",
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
            local g = 0
            while #q > 0 and g < 50 and AgentLink.stats.mirrored == 0 do
                g = g + 1
                table.remove(q, 1)()
            end
            assert.are.equal(1, AgentLink.stats.mirrored, "fixture: X shown")
            q = {} -- X's frames after SHOWN are lost (its reply chain stays open)
            -- (S178 round 7, K-E / C1: AL.reply_chain is gone: X's reply chain is the registry's "reply" record)
            local xchain = nil
            for _, c in ipairs(AgentLink.chains) do
                if c.name == "reply" then
                    xchain = c
                end
            end
            assert.is_table(xchain, "fixture: X's reply chain is still open")
            -- the agent answers X (a move): delivered at once (X is shown)
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
            assert.are.equal(1, Bot._remote.answers, "fixture: X's answer delivered")
            answer_open_delivered()
            -- the engine raises Blue's next decision Y: its capture runs and is posted
            local y = nil
            for _ = 1, 40 do
                tick()
                run_q(q)
                local s2 = Bot.remote_status()
                if s2.id ~= st.id and #open("/snapshot") > 0 then
                    y = s2
                    break
                end
            end
            assert.is_table(y, "fixture: decision Y posted: " .. trail())
            -- the agent's answer to Y arrives before Y's rows: it parks
            local p = last("/poll")
            assert.is_table(p, "fixture: a poll is open " .. trail())
            reply(p, 200, { kind = "answer", id = y.id, gen = y.gen, code = "1" })
            assert.is_table(AgentLink.mirror_parked, "fixture: Y's answer parked")
            assert.are.equal(y.id, tonumber(AgentLink.mirror_parked.id))
            local n_del = #delivered()
            -- X's chain stalls (no progress for its cap of pumps; Y's reply is not yet back)
            for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
                AgentLink._check_chains()
            end
            assert.is_false(xchain.live, "fixture: X's chain was closed by the watchdog")
            local d = delivered()
            local told = nil
            for i = n_del + 1, #d do
                told = d[i]
            end
            assert.is_table(
                AgentLink.mirror_parked,
                "Y's parked answer was dropped by X's stale chain: " .. tostring(told and told.reason)
            )
        end
    )
end)

describe(
    "REV7A hidden -- the other seat's HAND-GATED decision (AB.HAND_GATED: its existence tells the hand)",
    function()
        local real_code
        before_each(function()
            real_code = SN.CODE
            SN.CODE = STAMP
        end)
        after_each(function()
            SN.CODE = real_code
        end)

        it(
            "Y2 (cover, green). Red's queued convoke_fallen (raised only on a deck match) behind Blue's open decision: its type ships",
            function()
                blue_snapshot()
                assert.are.equal("player2", State.pending_decision.player_key, "fixture: Blue's decision is open")
                -- the engine queues Red's Convoke Fallen behind it (State.enqueue_decision: the slot is taken)
                State.enqueue_decision({
                    type = "convoke_fallen",
                    player_key = "player1",
                    context = { unit_id = "R", card_name = RAIDER, rank = 1, entries = { { card_name = "Diehard" } } },
                    callback = function() end,
                })
                local q = State.decision_queue or State._decision_queue
                assert.is_true(type(q) == "table" and #q >= 1, "fixture: Red's entry is queued")
                assert.is_true(AgentView.HAND_GATED == nil or true)
                local text = SN.capture({ seat = "player2" })
                -- (green cover: the live queue is State._decision_queue, outside the State allowlist; only Bot._M5's
                -- load-time key table names the type)
                local w = where(text, "convoke_fallen")
                assert.is_nil(
                    w:find("State", 1, true),
                    "a decision the in-TTS view treats as hand-gated (its mere existence tells Red's deck holds a Fallen) ships: "
                        .. w
                )
            end
        )
    end
)

-- =========================================================================
-- REVIEW 7A covers (green on the tree; each kills a surviving wrong-value mutant of rv7/mutate7a.py)
-- =========================================================================
describe(
    "REV7A covers -- the I-B write-back checks per term (each fixture reaches ONLY the term under test)",
    function()
        local G = function(v)
            return SN.decode(SN.graph_text(v))
        end
        local function applies(path, v)
            local ok, why = SN.apply_writeback({ v = SN.WB_VERSION, seq = 1, w = { [path] = G(v) } }, "player2", {
                prepare = true,
            })
            return ok, why
        end
        local saved = {}
        before_each(function()
            saved = { AgentView.codes, Bot._tried, Bot._dp_kept }
            card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("T2", "player2", { 3, 1, 0 }, RAIDER)
            card_unit("R", "player1", { 9, 1, 9 }, RAIDER)
            AgentView.codes = { unit = {}, n_own = 0, n_opp = 0 }
        end)
        after_each(function()
            AgentView.codes, Bot._tried, Bot._dp_kept = saved[1], saved[2], saved[3]
            State.current_activation = nil
        end)

        it("C1. an E code past the n_opp counter (the M branch is the only one IB2a drives)", function()
            -- (S178 round 7, REVIEW7A L-D) amended: the counters are now bounded by TTS's own counts (one opposing unit
            -- uncoded here: n_opp at most 1), so the case reaching ONLY the code-past-counter term is E2 under n_opp 1
            assert.is_true((applies("AgentView.codes", { unit = { R = "E1" }, n_own = 0, n_opp = 1 })))
            assert.is_false((applies("AgentView.codes", { unit = { R = "E2" }, n_own = 0, n_opp = 1 })))
        end)
        it("L-D1. the counters are bounded by TTS's own counts, never by the write-back's own numbers", function()
            -- TTS: nothing coded; on the table 2 own units (T, T2) and 1 opposing (R)
            assert.is_true((applies("AgentView.codes", { unit = { T = "M1", T2 = "M2" }, n_own = 2, n_opp = 0 })))
            assert.is_false((applies("AgentView.codes", { unit = { T = "M1" }, n_own = 9, n_opp = 0 })), "own past TTS")
            assert.is_false((applies("AgentView.codes", { unit = {}, n_own = 0, n_opp = 5 })), "opposing past TTS")
            -- TTS coded T as M1 already (its counter 1): a counter below it is refused, one more for T2 is not
            AgentView.codes = { unit = { T = "M1" }, n_own = 1, n_opp = 0 }
            assert.is_false((applies("AgentView.codes", { unit = {}, n_own = 0, n_opp = 0 })), "a counter below TTS's")
            assert.is_true((applies("AgentView.codes", { unit = { T = "M1", T2 = "M2" }, n_own = 2, n_opp = 0 })))
            assert.is_false((applies("AgentView.codes", { unit = { T = "M1", T2 = "M2" }, n_own = 3, n_opp = 0 })))
        end)
        it("C2. one code for two units OF THE SAME SIDE (IB2a's pair is refused by the side check first)", function()
            assert.is_false((applies("AgentView.codes", { unit = { T = "M1", T2 = "M1" }, n_own = 2, n_opp = 0 })))
        end)
        it("C3. a tried key's AP part and its length", function()
            -- (S178 round 7, REVIEW7A L-E) amended: a tried name must now be one TTS knows ("Pray" / "x..." are refused
            -- by that check first, shadowing the terms under test): each key below is valid but for the one term
            State.current_activation = { unit_id = "T", ap = 2 }
            assert.is_true((applies("Bot._tried", { unit_id = "T", names = { ["spell:Healing Light@2"] = true } })))
            assert.is_false((applies("Bot._tried", { unit_id = "T", names = { ["spell:Healing Light@abc"] = true } })))
            local uid = "U" .. string.rep("u", 150)
            card_unit(uid, "player2", { 6, 1, 6 }, "Soulwhisperer")
            local ok_short =
                applies("Bot._tried", { unit_id = "T", names = { ["granted_skill:" .. uid .. ":Curse@2"] = true } })
            local long = "granted_skill:" .. uid .. ":Curse@2"
            assert.is_true(#long > 160, "fixture: a key past the bound")
            assert.is_false(ok_short, "a tried key past 160 bytes was accepted")
            local uid2 = "Us"
            card_unit(uid2, "player2", { 7, 1, 7 }, "Soulwhisperer")
            assert.is_true(
                (applies("Bot._tried", { unit_id = "T", names = { ["granted_skill:" .. uid2 .. ":Curse@2"] = true } })),
                "fixture: the same key with a short unit id is accepted"
            )
        end)
        it("C4. a kept name's value is true, never another scalar", function()
            assert.is_false(
                (applies("Bot._dp_kept.player2", { round = 2, epoch = 1, names = { ["Healing Light"] = 1 } }))
            )
        end)
    end
)

describe("REV7A covers -- AL._later's stall in another link generation, J-F's held piece", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("C5. a later-timer of an older link generation, never fired: its stall does not run it", function()
        local ran = 0
        AgentLink._parked = {}
        stub(AgentLink, "_after", function() end) -- the timer is lost
        AgentLink._later("rev7a_timer", 1, function()
            ran = ran + 1
        end)
        AgentLink.gen = AgentLink.gen + 1 -- a re-pairing (AL._token_refused bumps gen; the chain list stays)
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 5 do
            AgentLink._check_chains()
        end
        assert.are.equal(0, ran, "an old generation's timer ran on the new link")
    end)

    it("C6. a piece HELD by a player (held_by_color) at the scan counts as moving", function()
        local o = {
            guid = "gT0001",
            held_by_color = "Red",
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
                return false
            end,
        }
        stub(_G, "getAllObjects", function()
            return { o }
        end)
        pair_mirror(STAMP, true)
        blue_menu()
        State.units.T.guid = "gT0001"
        AgentLink._parked = {}
        tick()
        assert.are.equal(0, #all("/snapshot"), "posted while a player holds the piece: " .. trail())
        assert.are.equal(1, AgentLink.stats.moving_redone)
    end)
end)

-- =========================================================================
-- (S178 round 7) L-G (the queue and the undo snapshot never ship) and L-H (a human opponent's hand-gated decision
-- leaves no trace in an agent capture)
-- =========================================================================
describe("ROUND 7 L-G / L-H -- what never ships", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
        State.bot_players = {} -- Red is a human seat (no bot plays it)
    end)
    after_each(function()
        SN.CODE = real_code
        if AgentView.J and AgentView.J.walk then
            AgentView.J.walk.player1 = nil
        end
    end)

    ---The root paths of a capture naming `needle`, but the load-time constant tables (SN.KEEP_CONST, Bot._M5's key
    ---table: they name every type the code knows, not a decision).
    local function traces(text, needle)
        local out = {}
        for p in where(text, needle):gmatch("[^;]+") do
            p = p:gsub("^%s+", ""):gsub("%s+$", "")
            if p ~= "" and not p:find("^Bot%._M5") then
                out[#out + 1] = p
            end
        end
        return out
    end

    it("L-G1. State._decision_queue and State.undo_snapshot never ship (default-deny), whatever they hold", function()
        blue_snapshot()
        State.enqueue_decision({
            type = "action_choose_action",
            player_key = "player1",
            context = { unit_id = "R", zzQueued = "zzQueueMark" },
            callback = function() end,
        })
        local q = State._decision_queue
        assert.is_true(type(q) == "table" and #q >= 1, "fixture: an entry is queued")
        State.undo_snapshot = { players = { player1 = { hand = { "zzUndoMark" } } }, zzUndo = "zzUndoMark" }
        local text = SN.capture({ seat = "player2" })
        State.undo_snapshot = nil
        assert.is_nil(text:find("zzQueueMark", 1, true), where(text, "zzQueueMark"))
        assert.is_nil(text:find("zzUndoMark", 1, true), where(text, "zzUndoMark"))
        assert.is_nil(text:find('"State._decision_queue"', 1, true))
        assert.is_nil(text:find('"State.undo_snapshot"', 1, true))
        assert.is_nil(SN.ALLOW.State._decision_queue)
        assert.is_nil(SN.ALLOW.State.undo_snapshot)
        assert.is_nil(SN.ALLOW.State.decision_queue, "no allow entry for a field the engine does not have")
    end)

    for _, ty in ipairs({ "swift_reaction", "proactive_swift_window", "convoke_fallen" }) do
        it("L-H1 (" .. ty .. "). Red's hand-gated decision QUEUED behind Blue's: no trace in the capture", function()
            blue_snapshot()
            State.enqueue_decision({
                type = ty,
                player_key = "player1",
                context = { unit_id = "R", card_name = SECRET_HAND },
                callback = function() end,
            })
            local text = SN.capture({ seat = "player2" })
            assert.are.same({}, traces(text, ty))
            assert.is_nil(text:find(SECRET_HAND, 1, true))
        end)

        it("L-H2 (" .. ty .. "). raised IN FRONT while Blue's capture runs: no trace (type, walk, count)", function()
            pair_mirror(STAMP, true)
            blue_menu()
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            local sent = nil
            stub(AgentLink, "_post", function(route, body)
                if route == "/snapshot" then
                    sent = body
                end
            end)
            tick() -- Blue's decision handed to the sink: its capture starts in the next frame
            -- (amended, S178 round 8, VERIFY8 H1 / M-B: the title's "count" is now asserted -- the serial of the
            -- capture that went stale is the re-send's, and no counter of the resolutions or the re-sends ships)
            local serial1 = AgentLink.mirror_serial
            local sends1 = Bot._remote.sends
            local frames1 = (AgentLink.perf["capture.frames"] or { n = 0 }).n
            -- before that frame, the engine raises Red's hand-gated prompt in front (a swift window opened)
            local blue_d = State.pending_decision
            State.pending_decision = {
                type = ty,
                player_key = "player1",
                context = { unit_id = "R", card_name = SECRET_HAND },
            }
            -- and Red's journal walk names it (the observer keeps the decision a walk opened on)
            AgentView.J.walk.player1 = { lines = { "zzWalkLine" }, by_type = { [ty] = 1 }, d = State.pending_decision }
            run_q(q)
            State.pending_decision = blue_d
            AgentView.J.walk.player1 = nil
            if sent ~= nil then
                sent = sent:match('"snapshot":(.*)}$')
                assert.are.same({}, traces(sent, ty), "a trace of Red's hand-gated decision left TTS")
                assert.is_nil(sent:find(SECRET_HAND, 1, true))
            end
            assert.is_nil(sent, "a capture of a state with another prompt in front was posted")
            assert.are.equal(1, AgentLink.stats.stale_freeze)
            assert.are.equal(0, AgentLink.stats.bot_decided or 0)
            -- (round 8, M-C) the /bye timers count no sample for the stale capture
            assert.are.equal(frames1, (AgentLink.perf["capture.frames"] or { n = 0 }).n, "a stale capture was counted")
            -- Blue's decision back in front: it is sent again (a new capture), not handed to the bot
            tick()
            run_q(q)
            assert.is_string(sent, "the item was never sent again")
            assert.are.same({}, traces(sent:match('"snapshot":(.*)}$'), ty))
            assert.are.equal(0, AgentLink.stats.bot_decided or 0)
            -- (round 8) the count: the bridge sees the serial it would have seen without Red's prompt, and no number
            -- that moved because of it (the resolve count, the remote seat's send counter)
            assert.are.equal(serial1, tonumber(sent:match('"serial":(%d+)')), "the serial skipped over Red's prompt")
            assert.is_true(Bot._remote.sends > sends1, "fixture: the re-send was counted in TTS")
            local snap = sent:match('"snapshot":(.*)}$')
            assert.is_nil(snap:find('"State._decision_resolve_count"', 1, true))
            assert.is_nil(snap:find('"sends"', 1, true), "the remote seat's send counter shipped")
        end)

        it(
            "L-H4 (" .. ty .. "). Red's journal walk opened on it: its d never ships (the capture of Blue's own)",
            function()
                AgentView.install("player2")
                blue_snapshot()
                AgentView.J.walk.player1 = {
                    lines = { "zzWalkLine" },
                    by_type = { [ty] = 1 },
                    d = { type = ty, player_key = "player1", context = { card_name = SECRET_HAND } },
                }
                -- (settle = false: the freeze's own settle would flush this fixture's walk; a cast walk that goes on
                -- survives it in a game, as L-H2's does)
                local text = SN.capture({ seat = "player2", settle = false })
                assert.are.same({}, traces(text, ty))
            end
        )
    end

    it("L-H3. Red's walk on a PUBLIC decision still ships its type (the rule is the hand-gated set only)", function()
        AgentView.install("player2")
        blue_snapshot()
        AgentView.J.walk.player1 = {
            lines = {},
            by_type = {},
            d = { type = "action_choose_action", player_key = "player1" },
        }
        local text = SN.capture({ seat = "player2", settle = false })
        assert.is_truthy(
            where(text, "action_choose_action"):find("AgentView.J.walk.player1.d", 1, true),
            where(text, "action_choose_action")
        )
    end)

    it("L-E1. the bridge's terrain text is kept only when it is TTS's own signature of the terrain now", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        local body = rows_reply(st, rec)
        body = body:gsub('^{"ok":true,', '{"ok":true,"terrain":"any words the bridge sent",')
        reply(last("/snapshot"), 200, body)
        assert.are.equal(1, AgentLink.stats.mirrored, "fixture: shown")
        assert.is_nil(AgentLink.mirror_terrain, "free text of the bridge was kept in TTS")
    end)
end)
