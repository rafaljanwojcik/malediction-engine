-- luacheck: ignore
-- S178 round 8: VERIFY8's repros (ported from ..\mirror_review8\spec\zz_ver8_spec.lua, watched RED before each fix)
-- and the round's covers (M-A .. M-G). Set-up copied from spec/s178_r7a_spec.lua lines 1-512.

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
-- VERIFY8 H1 (hidden information): State._decision_resolve_count ships raw in every capture, so a decision of the
-- OTHER seat that resolved out of the agent's sight (a hand-gated prompt: raised only because of that hand) moves a
-- number the bridge receives. Red = finding.
-- =========================================================================
describe("VER8 H1 -- Red's hand-gated prompt, raised and declined, changes nothing in Blue's capture", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
        State.bot_players = {}
    end)
    after_each(function()
        SN.CODE = real_code
    end)
    local function roots_diff(a, b)
        local ga, gb = SN.decode(a), SN.decode(b)
        local out = {}
        for k, v in pairs(ga.roots) do
            local w = gb.roots[k]
            if type(v) ~= "table" and v ~= w then
                out[#out + 1] = k .. "=" .. tostring(v) .. "->" .. tostring(w)
            end
        end
        table.sort(out)
        return table.concat(out, " ; ")
    end
    for _, ty in ipairs({ "convoke_fallen", "deploy_equip_select", "soul_tethering" }) do
        it("H1 (" .. ty .. ")", function()
            local d = blue_snapshot()
            local a = SN.capture({ seat = "player2", settle = false })
            State.pending_decision = nil
            State.set_pending_decision({
                type = ty,
                player_key = "player1",
                context = { unit_id = "R" },
                callback = function() end,
            })
            assert.are.equal(ty, State.pending_decision and State.pending_decision.type, "fixture: Red's prompt raised")
            State.resolve_decision("decline")
            State.pending_decision = d
            local b = SN.capture({ seat = "player2", settle = false })
            local diff = roots_diff(a, b)
            assert.are.equal("", diff, "Red's hidden prompt left a trace in Blue's capture: " .. diff)
        end)
    end
end)

-- =========================================================================
-- VERIFY8 H2 (hidden information, after the game): the link's timers name "the decision type in front of the
-- table" (AL.perf_what: State.pending_decision.type, ANY seat's) in their worst-step lists, and the whole report goes
-- to the bridge in the game's /bye (AL._game_over -> perf). A tick taken while Red's hand-gated prompt is up names
-- its type. Red = finding.
-- =========================================================================
describe("VER8 H2 -- the /bye timers never name the other seat's hand-gated prompt", function()
    it("H2 a tick while Red's swift_reaction is up", function()
        AgentLink.perf_reset()
        State.pending_decision = { type = "swift_reaction", player_key = "player1", context = {} }
        local tag = AgentLink.tick_tag()
        local t0 = AgentLink.perf_t0()
        assert.is_number(t0, "fixture: the timers are on")
        AgentLink.tick_end(t0, tag, nil)
        State.pending_decision = nil
        local rep = AgentLink.perf_report()
        assert.is_nil(rep:find("swift_reaction", 1, true), "the /bye perf report names it: " .. rep)
    end)
end)

-- =========================================================================
-- VERIFY8 F1 (fidelity, pre-existing) / M-A: a private line the mirror TOLD (AgentView.take_private in the mirror's
-- build) is taken in TTS too. The write-back of AgentView.private.<seat> carries the CONSUMPTION (the lines told,
-- TTS's own text), never new text: TTS removes exactly those, refuses a line it does not hold. (Ported: the verifier's
-- red repro wrote back the mirror's EMPTY list and expected TTS's emptied; under the owner's M-A call an empty list
-- names no line told, so the repro is the round trip itself: the mirror's own take, its own write-back.)
-- =========================================================================
describe("R8 M-A -- a private line the mirror told is taken in TTS too", function()
    local LINE = "[private player2] MIND HARVEST: you look at the enemy's hand, R2 (1 card): Healing Light"
    local LATER = "[private player2] ARK'S VISION: a later look"
    local private0
    before_each(function()
        private0 = AgentView.private
    end)
    after_each(function()
        AgentView.private = private0
        SN._last = nil
    end)

    ---The mirror's side in this process (as SN7d): load = the capture's roots, then the build's take, then its
    ---write-back text. TTS's list is put back as TTS holds it (the mirror's take emptied the shared table).
    local function mirror_told(tts_lines)
        blue_menu()
        AgentView.private = { player1 = {}, player2 = tts_lines }
        local g = SN.decode(SN.capture({ seat = "player2" }))
        SN._last = { g = g, built = {}, vals = {} }
        SN.wb_begin()
        local told = AgentView.take_private("player2")
        local wb = SN.writeback()
        SN._last = nil
        return wb, told
    end

    it("F1. the mirror's take, written back, removes the told line in TTS (a line added since stays)", function()
        local wb, told = mirror_told({ LINE })
        assert.are.same({ LINE }, told, "fixture: the mirror's build told the line")
        assert.is_string(wb, "the take is a change: a write-back")
        AgentView.private = { player1 = {}, player2 = { LINE, LATER } } -- TTS: the line, and one added since
        local ok, why = SN.apply_writeback(wb, "player2", { seq = 0 })
        assert.is_true(ok, tostring(why))
        assert.are.same({ LATER }, AgentView.private.player2, "TTS still holds the line the mirror told")
    end)

    it("F1b. a told line TTS does not hold is refused; nothing is written", function()
        local wb = mirror_told({ LINE })
        AgentView.private = { player1 = {}, player2 = { LATER } }
        local ok = SN.apply_writeback(wb, "player2", { seq = 0 })
        assert.is_false(ok)
        assert.are.same({ LATER }, AgentView.private.player2)
        -- the bridge's own words, as a told line: refused (never text into TTS)
        local own = '{"v":4,"seq":1,"w":{"AgentView.private.player2":'
            .. SN.graph_text({ "the bridge's words" })
            .. "}}"
        assert.is_false((SN.apply_writeback(own, "player2", { seq = 0 })))
        -- not a list
        local odd = '{"v":4,"seq":1,"w":{"AgentView.private.player2":' .. SN.graph_text({ [2] = LATER }) .. "}}"
        assert.is_false((SN.apply_writeback(odd, "player2", { seq = 0 })))
        assert.are.same({ LATER }, AgentView.private.player2)
    end)

    it("F1c. cumulative write-backs of one capture remove a line once (the capture's ledger)", function()
        local wb = mirror_told({ LINE, LINE })
        AgentView.private = { player1 = {}, player2 = { LINE, LINE, LATER } }
        local led = {}
        assert.is_true((SN.apply_writeback(wb, "player2", { seq = 0, taken = led })))
        assert.are.same({ LATER }, AgentView.private.player2)
        local wb2 = wb:gsub('"seq":1', '"seq":2', 1)
        local ok, why = SN.apply_writeback(wb2, "player2", { seq = 1, taken = led })
        assert.is_true(ok, "the same consumption again (cumulative) is not a refusal: " .. tostring(why))
        assert.are.same({ LATER }, AgentView.private.player2, "removed once")
        -- one of two equal lines told: one copy removed
        local one = '{"v":4,"seq":1,"w":{"AgentView.private.player2":' .. SN.graph_text({ LINE }) .. "}}"
        AgentView.private.player2 = { LINE, LATER, LINE }
        assert.is_true((SN.apply_writeback(one, "player2", { seq = 0, taken = {} })))
        assert.are.same({ LATER, LINE }, AgentView.private.player2)
    end)

    it("F1d. the undo puts the taken lines back at their places; a line TTS added meanwhile stays", function()
        local wb = mirror_told({ LINE })
        AgentView.private = { player1 = {}, player2 = { LATER, LINE } }
        local led = {}
        local ok, _, _, _, commit = SN.apply_writeback(wb, "player2", { seq = 0, prepare = true, taken = led })
        assert.is_true(ok)
        local undo = commit()
        assert.are.same({ LATER }, AgentView.private.player2)
        table.insert(AgentView.private.player2, "added by TTS meanwhile")
        undo()
        assert.are.same({ LATER, LINE, "added by TTS meanwhile" }, AgentView.private.player2)
        assert.are.equal(0, led["AgentView.private.player2"][LINE], "the ledger taken back too")
    end)

    it("F1e. the mirror's own new line is never written back (no new text): nothing told, no write-back", function()
        blue_menu()
        AgentView.private = { player1 = {}, player2 = {} }
        local g = SN.decode(SN.capture({ seat = "player2" }))
        SN._last = { g = g, built = {}, vals = {} }
        SN.wb_begin()
        table.insert(AgentView.private.player2, "a line the mirror made")
        assert.is_nil(SN.writeback())
    end)

    it(
        "F1f. AgentLink: the capture's write-backs share one ledger (the reply's, then a query's cumulative one)",
        function()
            local wb = mirror_told({ LINE })
            AgentView.private = { player1 = {}, player2 = { LINE, LATER } }
            AgentLink.mirror_cur = { id = 7, gen = 1, serial = 3, seq = 0, replied = true }
            local ok = AgentLink._apply_writeback(7, 3, AgentLink.decode(wb), false, true)
            assert.is_true(ok, tostring(AgentLink.last_wb_refusal))
            local ok2 = AgentLink._apply_writeback(7, 3, AgentLink.decode((wb:gsub('"seq":1', '"seq":2', 1))))
            assert.is_true(ok2, tostring(AgentLink.last_wb_refusal))
            assert.is_nil(AgentLink.last_wb_refusal)
            assert.are.same({ LATER }, AgentView.private.player2)
            AgentLink.mirror_cur = nil
        end
    )
end)

-- =========================================================================
-- M-A audit: the other "forget once" memory a build changes in TTS-owned view memory -- AB.known_top (a public known
-- card, set by TTS's journal observer; AB.known_cards forgets it once played / piled / shuffled away). "clear": the
-- write-back may only forget it.
-- =========================================================================
describe("R8 M-A audit -- a known card the mirror's build forgot is forgotten in TTS too", function()
    local kt0, played0
    before_each(function()
        kt0, played0 = AgentView.known_top, AgentView.played
    end)
    after_each(function()
        AgentView.known_top, AgentView.played = kt0, played0
        SN._last = nil
    end)
    local function entry()
        return { card = "Healing Light", round = 2, deck_n = 1, played0 = 0, piles0 = 0, shuffles0 = 0, by = "x" }
    end

    it("KT1. AB.known_cards forgets it in the mirror's build; the write-back clears TTS's", function()
        blue_menu()
        AgentView.known_top = { player1 = entry() }
        AgentView.played = { player1 = {}, player2 = {} }
        local g = SN.decode(SN.capture({ seat = "player2" }))
        SN._last = { g = g, built = {}, vals = {} }
        SN.wb_begin()
        AgentView.played.player1["Healing Light"] = 1 -- seen played since (in TTS: the journal observer)
        AgentView.known_cards("player2")
        assert.is_nil(AgentView.known_top.player1, "fixture: the build forgot it")
        local wb = SN.writeback()
        SN._last = nil
        assert.is_string(wb)
        AgentView.known_top = { player1 = entry() } -- TTS still holds it
        local ok, why = SN.apply_writeback(wb, "player2", { seq = 0 })
        assert.is_true(ok, tostring(why))
        assert.is_nil(AgentView.known_top.player1)
    end)

    it("KT2. a write-back can never set a known card; a build that set one sends nothing", function()
        blue_menu()
        AgentView.known_top = {}
        local set = '{"v":4,"seq":1,"w":{"AgentView.known_top.player1":' .. SN.graph_text(entry()) .. "}}"
        assert.is_false((SN.apply_writeback(set, "player2", { seq = 0 })))
        assert.is_nil(AgentView.known_top.player1)
        local g = SN.decode(SN.capture({ seat = "player2" }))
        SN._last = { g = g, built = {}, vals = {} }
        SN.wb_begin()
        AgentView.known_top.player1 = entry()
        assert.is_nil(SN.writeback())
    end)
end)

-- =========================================================================
-- M-B audit: the WHOLE capture (every table, every value, by path) before and after a hand-gated prompt of the other
-- seat is raised and declined. Nothing may differ. (The verifier's H1 compared the scalar roots only.)
-- =========================================================================
---Every leaf of a snapshot text by its path ("root.key.key"), tables walked through their refs (each once per path).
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
SN._r8_leaves = leaves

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

describe("R8 M-B audit -- the other seat's silent resolution leaves no trace anywhere in the capture", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
        State.bot_players = {}
    end)
    after_each(function()
        SN.CODE = real_code
    end)
    local types = {}
    for ty in pairs(AgentView.HAND_GATED) do
        types[#types + 1] = ty
    end
    table.sort(types)
    for _, ty in ipairs(types) do
        it("AU1 (" .. ty .. ")", function()
            AgentView.install("player2") -- the journal's observers armed, as in a game
            local d = blue_snapshot()
            local a = SN.capture({ seat = "player2", settle = false })
            State.pending_decision = nil
            State.set_pending_decision({
                type = ty,
                player_key = "player1",
                context = { unit_id = "R" },
                callback = function() end,
            })
            State.resolve_decision("decline")
            State.pending_decision = d
            local b = SN.capture({ seat = "player2", settle = false })
            local diff = leaves_diff(a, b)
            assert.are.equal("", table.concat(diff, " ; "), "a trace of Red's hidden prompt")
        end)
    end
end)

-- =========================================================================
-- M-B: the numbers that moved on the other seat's silent resolutions no longer ship
-- =========================================================================
describe("R8 M-B -- no number that moves on the other seat's silent resolution ships", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
        State.bot_players = {}
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("MB1. the resolve count, the remote seat's counters and its watch are not in the capture", function()
        blue_snapshot()
        State._decision_resolve_count = 4242
        local R = Bot._remote
        R.sends, R.stale, R.refused, R.answers = 3131, 3232, 3333, 7
        R.cur.w = { seq_before = 4240, seq_after = 4241, decision = R.cur.decision }
        R.cur.stale_resends, R.cur.ticks, R.cur.wait = 3434, 3535, 3636
        local lv = leaves(SN.capture({ seat = "player2", settle = false }))
        local bad = {}
        for p, v in pairs(lv) do
            if v == "4242" or v == "4240" or v == "4241" or v:find("^3[1-6]3[1-6]$") then
                bad[#bad + 1] = p .. "=" .. v
            end
        end
        table.sort(bad)
        assert.are.same({}, bad)
        assert.is_nil(SN.ALLOW.State._decision_resolve_count)
        -- what the builds read of the remote seat still ships
        assert.are.equal(tostring(R.cur.id), lv["Bot._remote.cur.id"])
        assert.are.equal(tostring(R.gen), lv["Bot._remote.gen"])
    end)

    it("MB2. a cast walk of the other seat begun and cancelled out of sight gives its number back", function()
        AgentView.install("player2")
        local J = AgentView.J
        J.walk_seq = 4
        -- Red's walk became a cast walk (a hidden window's cast picker) and is then cancelled: no line names it
        J.walk.player1 = { lines = {}, by_type = {}, cast = true, id = 5 }
        J.walk_seq = 5
        -- (the prompt in front is another seat's public one: the walk does not go on)
        State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
        AgentView.journal_walk_settle("player1")
        assert.is_nil(J.walk.player1, "fixture: the walk ended")
        assert.are.equal(4, J.walk_seq, "the next walk's number skipped over the cancelled one")
        -- the agent seat's own cancelled walk keeps its number (it was in its own walks_open)
        J.walk.player2 = { lines = {}, by_type = {}, cast = true, id = 5 }
        J.walk_seq = 5
        State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
        AgentView.journal_walk_settle("player2")
        assert.is_nil(J.walk.player2, "fixture: the walk ended")
        assert.are.equal(5, J.walk_seq)
        -- a number already followed by another is kept (no reuse of one a line may carry)
        J.walk.player1 = { lines = {}, by_type = {}, cast = true, id = 5 }
        J.walk_seq = 6
        State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
        AgentView.journal_walk_settle("player1")
        assert.are.equal(6, J.walk_seq)
        State.pending_decision = nil
    end)
end)

-- =========================================================================
-- M-C (VERIFY8 H2): a timer entry names a decision type only for the agent seat's own decision
-- =========================================================================
describe("R8 M-C -- the timers name only the agent seat's decisions", function()
    it("MC1. the agent seat's own type is named; any other seat's is 'other'", function()
        AgentLink.perf_reset()
        AgentLink.SEAT = "player2"
        State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
        AgentLink.perf_add("x", 5, AgentLink.perf_what())
        State.pending_decision = { type = "convoke_fallen", player_key = "player1", context = {} }
        AgentLink.perf_add("x", 6, AgentLink.perf_what())
        State.pending_decision = nil
        local rep = AgentLink.perf_report()
        assert.is_truthy(rep:find("action_choose_action", 1, true), rep)
        assert.is_truthy(rep:find("6 other", 1, true), rep)
        assert.is_nil(rep:find("convoke_fallen", 1, true), rep)
    end)
end)

-- =========================================================================
-- M-E (VERIFY8 K2): the protocol is bumped and the hello names it
-- =========================================================================
describe("R8 M-E -- the mod speaks protocol 2", function()
    it("ME3. the pairing and the hello name protocol 2", function()
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        assert.are.equal(2, last("/pair").body.protocol)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
        assert.are.equal(2, last("/hello").body.protocol)
    end)
end)

-- =========================================================================
-- M-F: covers for VERIFY8's surviving mutations V5, V8, V11, V16
-- =========================================================================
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

describe("R8 M-F -- the answer numbers' edges and K-D's stamp (VERIFY8 V5, V8, V11, V16)", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("V5. a bridge's FIRST answer (number 1) is named by its ack and by the re-send that refuses it", function()
        pair_from_menu()
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 1 })
        local ds = bodies("/delivered")
        assert.are.equal(1, ds[#ds].seq)
        assert.are.equal(1, Bot._remote.cur.last_seq, "the first answer's number is kept")
        local dec = bodies("/decision")
        assert.is_true(dec[#dec].refused == true, "fixture: the re-send")
        assert.are.equal(1, dec[#dec].answer_seq, "the re-send names answer number 1")
    end)

    ---Blue's menu shown (rows installed), then an answer the engine refuses ("99", number `seq`): the re-send's
    ---capture is under way with its frames queued in `q` (as s178_r7 K-D's fixture).
    local function shown_then_refused(seq)
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        assert.is_falsy(Bot._remote.cur.rows_pending, "fixture: rows installed")
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = seq or 1 })
        assert.is_table(AgentLink.mirror_pending, "fixture: the re-send's capture runs")
        return st, q, rec
    end
    local function stall(q)
        for k = #q, 1, -1 do
            q[k] = nil
        end
        for _ = 1, AgentLink.MIRROR_STALL_PUMPS + 2 do
            AgentLink.pump()
        end
    end

    it(
        "V8. an answer parked behind a failed re-send, dropped when the bot takes it, is told back WITH its number",
        function()
            local st, q = shown_then_refused()
            stub(Bot, "_act", function() end)
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1", seq = 2 })
            assert.is_table(AgentLink.mirror_parked, "fixture: parked behind the re-send")
            Bot._remote.answers = Bot._remote.answers + 1 -- a plan's earlier step ran meanwhile: the bot takes it
            stall(q)
            assert.are.equal(1, AgentLink.stats.bot_decided, trail())
            assert.is_nil(AgentLink.mirror_parked)
            local ds = delivered()
            local last_d = ds[#ds]
            assert.is_false(last_d.ok, "fixture: the parked answer told back")
            assert.are.equal(2, last_d.seq, "the dropped answer's ack names its own number")
            assert.are.equal(st.gen, last_d.gen)
        end
    )

    it("V11. K-D's stamp is the FIRST send's: a re-send shown later never re-takes it", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        local stamp1 = AgentLink.rows_stamp
        assert.is_table(stamp1, "fixture: the first send shown")
        -- a plan's earlier step is carried out (the installed rows were built before it)
        Bot._remote.answers = Bot._remote.answers + 1
        -- a refused answer: its re-send is posted and SHOWN
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 1 })
        answer_open_delivered()
        local s2 = last("/snapshot")
        assert.is_table(s2, "fixture: the re-send was posted " .. trail())
        reply(s2, 200, rows_reply(Bot.remote_status(), rec, AgentLink.mirror_serial))
        assert.are.equal(2, AgentLink.stats.mirrored, "fixture: the re-send shown")
        assert.are.same(stamp1, AgentLink.rows_stamp, "the stamp was taken again at a re-send")
        -- a second refusal whose re-send fails: the state changed since the rows were built: the bot, not kept
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99", seq = 2 })
        assert.is_table(AgentLink.mirror_pending, "fixture: the second re-send's capture runs")
        stall(q)
        assert.are.equal(0, AgentLink.stats.resend_kept or 0, "kept on rows built before a step ran")
        assert.are.equal(1, AgentLink.stats.bot_decided, trail())
    end)

    it("V16. every relic verb's button id is a tried key the write-back accepts; another word is refused", function()
        card_unit("C", "player2", { 4, 1, 0 }, "Soulwhisperer")
        State.current_activation = { unit_id = "C", ap = 2 }
        for _, r in ipairs({ "fang_melee", "fang_ranged", "spelleater", "everkeep" }) do
            local why = SN.WB_CHECK.tried({ unit_id = "C", names = { ["relic:" .. r .. "@1"] = true } }, "player2")
            assert.is_nil(why, r .. ": " .. tostring(why))
        end
        assert.is_string(SN.WB_CHECK.tried({ unit_id = "C", names = { ["relic:fang_cannon@1"] = true } }, "player2"))
        State.current_activation = nil
    end)
end)

-- =========================================================================
-- M-G: a tried key gone stale (a card took the unit's skill mid-activation) is dropped, never a refusal
-- =========================================================================
describe("R8 M-G -- a stale tried key is dropped from the write-back", function()
    local saved_tried
    before_each(function()
        saved_tried = Bot._tried
    end)
    after_each(function()
        Bot._tried = saved_tried
        State.current_activation = nil
    end)
    local function tried_wb(names)
        return '{"v":4,"seq":1,"w":{"Bot._tried":' .. SN.graph_text({ unit_id = "C", names = names }) .. "}}"
    end

    it("MG1. a skill TTS knows that the unit no longer has: the key is dropped, the rest written", function()
        card_unit("C", "player2", { 4, 1, 0 }, "Soulwhisperer") -- Curse
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        State.current_activation = { unit_id = "C", ap = 2 }
        assert.is_not_nil(APSkills.DEFINITIONS.Heal, "fixture: Heal is a skill TTS knows")
        assert.is_falsy(EffectRegistry.has_skill("C", "Heal"), "fixture: C has no Heal")
        local ok, why = SN.apply_writeback(
            tried_wb({
                ["skill:Curse@1"] = true,
                ["skill:Heal@1"] = true, -- C's Heal taken away mid-activation (a card)
                ["granted_skill:T:Curse@2"] = true, -- T never had Curse (the grant's skill lost)
                ["spell:Healing Light@2"] = true,
            }),
            "player2",
            {}
        )
        assert.is_true(ok, tostring(why))
        local names = {}
        for k in pairs(Bot._tried.names) do
            names[#names + 1] = k
        end
        table.sort(names)
        assert.are.same({ "skill:Curse@1", "spell:Healing Light@2" }, names)
    end)

    it("MG2. a name TTS does not know as a skill at all is still refused (nothing written)", function()
        card_unit("C", "player2", { 4, 1, 0 }, "Soulwhisperer")
        State.current_activation = { unit_id = "C", ap = 2 }
        Bot._tried = nil
        for _, names in ipairs({
            { ["skill:Curse@1"] = true, ["skill:Not A Skill@1"] = true },
            { ["granted_skill:C:any words@2"] = true },
        }) do
            assert.is_false((SN.apply_writeback(tried_wb(names), "player2", {})))
            assert.is_nil(Bot._tried)
        end
    end)
end)

describe("R8 M-A -- a build that told nothing sends no consumption", function()
    local private0
    before_each(function()
        private0 = AgentView.private
    end)
    after_each(function()
        AgentView.private = private0
        SN._last = nil
    end)
    it(
        "F1g. a private line still waiting in the mirror (a query's build, no events read) is never sent as told",
        function()
            blue_menu()
            AgentView.private = { player1 = {}, player2 = { "[private player2] a look not yet told" } }
            local g = SN.decode(SN.capture({ seat = "player2" }))
            SN._last = { g = g, built = {}, vals = {} }
            SN.wb_begin()
            AgentView.J.cursor.player2 = (AgentView.J.cursor.player2 or 0) + 3 -- another change: a write-back is made
            local wb = SN.writeback()
            assert.is_string(wb)
            assert.is_nil(wb:find('"AgentView.private.player2"', 1, true), "an untold line was sent as told: " .. wb)
        end
    )
end)

-- =========================================================================
-- Found by the chained game G7 (liena / thundersteps seed 73, agent player2, decision 131): the mirror's rows of a
-- Mystic Reverberation prompt (raised in the OTHER seat's activation by its own text) arm the seat's cast plan; the
-- recipe check refused them ("a plan inside the other seat's activation") and the built-in bot took the decision
-- =========================================================================
describe(
    "R8 G7 -- the mirror's Mystic Reverberation rows arm the seat's own plan in the other seat's activation",
    function()
        after_each(function()
            State.current_activation = nil
            State.pending_decision = nil
        end)
        it(
            "MR1. its own prompt and its own card: accepted; another card, another seat or another prompt: refused",
            function()
                card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
                card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
                State.current_activation = { unit_id = "R", ap = 1 } -- Red's activation
                local check = Bot.RECIPE_CHECK.arm_plan
                State.pending_decision = {
                    type = "mystic_reverberation",
                    player_key = "player2",
                    context = { card_name = "Healing Light", bearer_id = "T", entries = {} },
                }
                assert.is_true((check({ n = 2, "player2", "Healing Light" }, "player2")))
                assert.is_false((check({ n = 2, "player2", "Diehard" }, "player2")), "another card")
                assert.is_false((check({ n = 2, "player1", "Healing Light" }, "player2")), "another seat's plan")
                State.pending_decision.player_key = "player1"
                assert.is_false((check({ n = 2, "player2", "Healing Light" }, "player2")), "the other seat's prompt")
                State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
                assert.is_false((check({ n = 2, "player2", "Healing Light" }, "player2")), "another prompt")
            end
        )
    end
)

-- =========================================================================
-- Found by the chained game G6 (liena / londriel seed 71, agent player1, decision 56; reversed pairs order; the same
-- 2 differences on the round-7 tree, 0 in forward order): three "move" rows (one label, three points) took the bot's
-- list order, which follows the engine's pairs order. The final sort now orders rows of one label by their point.
-- =========================================================================
describe("R8 G6 -- rows of one label at different points are in the points' order", function()
    it("MV1. the bot's move rows in either order give the same option list", function()
        local d = blue_menu()
        local rows = {
            { label = "move", value = { action = "move", destination = { 3.1, 1.1, -8.6 } } },
            { label = "move", value = { action = "move", destination = { -1.4, 1.1, -8.4 } } },
            { label = "move", value = { action = "move", destination = { 2.1, 1.1, -8.1 } } },
        }
        local out = {}
        for _, order in ipairs({ { 1, 2, 3 }, { 3, 1, 2 }, { 2, 3, 1 } }) do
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
                    pts[#pts + 1] = tostring(o.code) .. "@" .. tostring(o.x) .. "," .. tostring(o.z)
                end
            end
            out[#out + 1] = table.concat(pts, " ")
        end
        assert.truthy(out[1]:find("-1.4", 1, true), "fixture: the move rows are listed: '" .. out[1] .. "'")
        assert.are.equal(out[1], out[2])
        assert.are.equal(out[1], out[3])
        local x1 = tonumber(out[1]:match("@([%-%d%.]+),"))
        assert.are.equal(-1.4, x1, "the lowest point first: " .. out[1])
    end)
end)
