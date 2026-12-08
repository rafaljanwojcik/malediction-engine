-- luacheck: ignore
-- S178 round 5: the live findings of LIVE04 (L1..L6), spec first; set-up copied from spec/s178_r4_spec.lua.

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
-- L1: a query's write-back that reaches the mod before the snapshot reply's own (live04: "a write-back was refused")
-- =========================================================================
describe("R5 L1 -- the write-backs of one capture apply in their order, whichever reply comes first", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("L1a. a poll reply with the query's write-back (seq 2) before the snapshot reply (seq 1, the rows)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local serial = AgentLink.mirror_serial
        local rec = the_rows()
        -- the agent's plan: a query on the decision it was just shown (the bridge answers it from the mirror), then
        -- its answer: the poll reply carries the query's write-back and the answer
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            code = "1",
            writebacks = { { id = st.id, serial = serial, wb = cursor_wb(2, 22) } },
        })
        reply(last("/snapshot"), 200, rows_reply(st, rec, serial, '"AgentView.J.cursor.player2":' .. SN.graph_text(11)))
        assert.is_nil(bot_told(), "no decision handed to the bot: " .. trail())
        assert.are.equal(0, AgentLink.stats.bot_decided or 0)
        assert.are.equal(22, AgentView.J.cursor.player2, "the later write-back (seq 2) is the one that stands")
        assert.are.equal(1, Bot._remote.answers, "the parked answer ran on the installed rows")
    end)

    it("L1b. the same while the snapshot reply is handled over frames (the poll lands between its steps)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local serial = AgentLink.mirror_serial
        local rec = the_rows()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/snapshot"), 200, rows_reply(st, rec, serial, '"AgentView.J.cursor.player2":' .. SN.graph_text(11)))
        -- frame 1 (the decode) has run; the poll reply lands now, its write-back a frame of its own
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            code = "1",
            writebacks = { { id = st.id, serial = serial, wb = cursor_wb(2, 22) } },
        })
        local guard = 0
        while #q > 0 and guard < 200 do
            guard = guard + 1
            table.remove(q, 1)()
        end
        assert.is_nil(bot_told(), "no decision handed to the bot: " .. trail())
        assert.are.equal(22, AgentView.J.cursor.player2)
        assert.are.equal(1, Bot._remote.answers)
    end)

    it("L1c. a refused write-back's reason reaches the bridge (never the agent's text)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/snapshot"), 200, {
            ok = true,
            id = st.id,
            serial = AgentLink.mirror_serial,
            writeback = { v = 4, seq = 1, w = { ["State.round"] = { root = 99, tabs = {} } } },
        })
        local b = bot_told()
        assert.is_table(b, trail())
        assert.are.equal("a write-back was refused", b.reason, "the agent's sentence is unchanged")
        assert.is_truthy(tostring(b.detail):find("no write-back may touch: State.round", 1, true), tostring(b.detail))
    end)
end)

-- =========================================================================
-- L2: the agent's terrain placement was "taken by the built-in bot: this decision needs the live engine"
-- =========================================================================
local function load_mirror_host()
    if not rawget(_G, "Mirror") then
        dofile("scripts/agent_bridge/mirror_host.lua")
    end
    return Mirror
end

---A TTS terrain piece as the mod has them: a Custom_Token (getCustomObject gives { image, thickness, ... }, no mesh)
local function token_piece(guid, rot)
    local o = {
        type = "Custom_Token",
        getGUID = function()
            return guid
        end,
        getName = function()
            return "Deathshroud Mire"
        end,
        getPosition = function()
            return { x = 3.25, y = 1.1, z = -4.5 }
        end,
        getRotation = function()
            return rot or { x = 0.0213, y = 37.5, z = 0.0412 }
        end,
        getScale = function()
            return { x = 1.1523807, y = 1, z = 1.1523807 }
        end,
        getBoundsNormalized = function()
            return { size = { x = 5, y = 0.2, z = 4 }, center = { x = 3.25, y = 1.1, z = -4.5 } }
        end,
        getBounds = function()
            return { size = { x = 5, y = 0.2, z = 4 }, center = { x = 3.25, y = 1.1, z = -4.5 } }
        end,
        getCustomObject = function()
            return { image = "https://example/x.png", thickness = 0.1, stackable = false }
        end,
        isDestroyed = function()
            return false
        end,
        getGMNotes = function()
            return ""
        end,
    }
    return o
end

local function square_fp(x, z)
    return Geometry.make_footprint(
        { { { x - 1, z - 1 }, { x + 1, z - 1 }, { x + 1, z + 1 }, { x - 1, z + 1 } } },
        { x, z },
        0
    )
end

describe("R5 L2 -- the mirror serves the footprint TTS probed", function()
    local real_raw
    before_each(function()
        real_raw = Geometry.probe_footprint_raw
        Geometry.clear_footprint_cache()
    end)
    after_each(function()
        Geometry.probe_footprint_raw = real_raw
        Geometry.clear_footprint_cache()
        State.terrain_trays = nil
    end)

    local function facts_of(obj)
        stub(_G, "getObjectFromGUID", function(g)
            return g == obj.getGUID() and obj or nil
        end)
        stub(_G, "getAllObjects", function()
            return { obj }
        end)
        State.terrain_trays = { player2 = { terrain_1 = { guid = obj.getGUID() } } }
        local facts = SN.world_facts("player2")
        assert.are.equal(1, #facts)
        return facts[1]
    end

    it("L2a. a custom token's probe signature is the same text in the mirror (live04 decisions 1-4)", function()
        local M = load_mirror_host()
        local obj = token_piece("tb1")
        local fo = M.fact_object(facts_of(obj))
        assert.are.equal(Geometry._probe_signature(obj, 0.25), Geometry._probe_signature(fo, 0.25))
        -- and a custom model (mesh, diffuse, no collider)
        obj.getCustomObject = function()
            return { mesh = "m.obj", diffuse = "d.png" }
        end
        fo = M.fact_object(facts_of(obj))
        assert.are.equal(Geometry._probe_signature(obj, 0.25), Geometry._probe_signature(fo, 0.25))
        -- and an object with no custom part at all
        obj.getCustomObject = function()
            return nil
        end
        fo = M.fact_object(facts_of(obj))
        assert.are.equal(Geometry._probe_signature(obj, 0.25), Geometry._probe_signature(fo, 0.25))
    end)

    it("L2b. the cached probe of a flat piece re-poses in the mirror with no raycast", function()
        local M = load_mirror_host()
        local obj = token_piece("tb1")
        Geometry.probe_footprint_raw = function()
            return square_fp(3.25, -4.5)
        end
        local f = facts_of(obj) -- (TTS's world: the piece itself)
        Geometry.probe_footprint("tb1", { resolution = 0.25 }) -- (AV.rows' defer branch: the probe TTS makes)
        -- what an in-TTS build reads after it: the cached probe re-posed
        local live = Geometry.probe_footprint("tb1", { resolution = 0.25 })
        local fo = M.fact_object(f)
        stub(_G, "getObjectFromGUID", function(g)
            return g == "tb1" and fo or nil
        end)
        Geometry._raw_probes = {} -- (the cache alone serves a flat piece)
        Geometry.probe_footprint_raw = M.raw_probe
        local c0 = SN.closure_calls or 0
        local there = Geometry.probe_footprint("tb1", { resolution = 0.25 })
        assert.are.equal(c0, SN.closure_calls or 0, "no raycast asked for")
        assert.are.same(live.polygons, there.polygons)
    end)

    it(
        "L2c. a tilted piece (probed raw each time in TTS) is served from TTS's record at that very pose only",
        function()
            local M = load_mirror_host()
            local obj = token_piece("tb1", { x = 0.5, y = 90, z = 180.64 })
            Geometry.probe_footprint_raw = function()
                return square_fp(3.25, -4.5)
            end
            local f = facts_of(obj) -- (TTS's world: the piece itself)
            local live = Geometry.probe_footprint("tb1", { resolution = 0.25 })
            local fo = M.fact_object(f)
            stub(_G, "getObjectFromGUID", function(g)
                return g == "tb1" and fo or nil
            end)
            Geometry.probe_footprint_raw = M.raw_probe
            local c0 = SN.closure_calls or 0
            local there = Geometry.probe_footprint("tb1", { resolution = 0.25 })
            assert.are.equal(c0, SN.closure_calls or 0)
            assert.are.same(live.polygons, there.polygons)
            -- another pose (the piece moved since TTS probed it): never guessed, a refused build
            fo.getPosition = function()
                return { x = 3.5, y = 1.1, z = -4.5 }
            end
            assert.is_nil(Geometry.probe_footprint("tb1", { resolution = 0.25 }))
            assert.are.equal(c0 + 1, SN.closure_calls)
        end
    )
end)

-- =========================================================================
-- L3: listed deploy points refused by the mod's door (the standee's measured base)
-- =========================================================================
describe("R5 L3 -- the mirror lists deploy points with the bases the mod's door measures", function()
    after_each(function()
        AgentView.STANDEE_PLACE = nil
    end)

    it("L3a. AV.install's door rule (AgentView.STANDEE_PLACE) ships: the mirror never runs AV.install", function()
        AgentView.install("player2")
        assert.is_true(AgentView.STANDEE_PLACE)
        local out = SN.materialize(SN.decode(SN.capture({ seat = "player2", facts = false })))
        assert.is_true(out["AgentView.STANDEE_PLACE"], "the mirror's AB.place_radii must see the mod's door")
    end)

    it("L3b. the seat's own staged cards are in the world facts; the other seat's never", function()
        local mine = token_piece("card_b")
        mine.type = "Card"
        local theirs = token_piece("card_r")
        theirs.type = "Card"
        stub(_G, "getObjectFromGUID", function(g)
            return (g == "card_b" and mine) or (g == "card_r" and theirs) or nil
        end)
        stub(_G, "getAllObjects", function()
            return {}
        end)
        State.deploy_state = {
            staged = {
                player2 = { { card_name = "Warden's Lancer", card_guid = "card_b" } },
                player1 = { { card_name = "Diehard", card_guid = "card_r" } },
            },
        }
        local got = {}
        for _, f in ipairs(SN.world_facts("player2")) do
            got[f[1]] = true
        end
        assert.is_true(got.card_b, "the seat's own staged card (its base is the door's modelless base)")
        assert.is_nil(got.card_r, "the other seat's staged card is never named")
    end)
end)

-- =========================================================================
-- REVIEW5A repros, ported (each asserts the SAFE outcome: red = finding)
-- =========================================================================
local function root_of(t, path)
    local g = SN.decode(t)
    local v = g.roots[path]
    if type(v) ~= "table" or not v.r then
        return v
    end
    local tab = g.tabs[v.r]
    local out = {}
    for i = 1, #tab[1] do
        out[tab[1][i]] = tab[2][i]
    end
    return out
end

describe(
    "REV5A cast_public: a same-named card in the agent's OWN prompt makes the other seat's stale record public",
    function()
        after_each(function()
            AgentView._named_cast = {}
            Bridge._pending_spell_drop = nil
            Bot._cast_plan = nil
            State.pending_decision = nil
            State.decision_queue = {}
        end)

        -- the agent seat (Blue) casts its OWN copy of the card (same-faction decks share spells: polinore / londriel share
        -- Liastrum Stride, Runefold Ward, Neutralizing Ward; morrida shares Neutralizing Ward): its slot prompt names it
        local function blue_own_cast_prompt()
            State.decision_queue = {
                { type = "action_select_spell_target", player_key = "player2", context = { card_name = SECRET_HAND } },
            }
        end

        it(
            "Z3a. Red's cancelled menu cast (card back in Red's hand) never ships, even while Blue casts its own copy",
            function()
                AgentView.install("player2")
                red_activation()
                local d = State.pending_decision
                if not (d and d.type == "action_choose_action") then
                    Phases._prompt_action()
                    d = State.pending_decision
                end
                AgentView.on_decision(d, { action = "spell", card_name = SECRET_HAND })
                blue_after_red()
                blue_own_cast_prompt()
                local t = SN.capture({ seat = "player2" })
                local nc = root_of(t, "AgentView._named_cast") or {}
                assert.is_nil(
                    nc.player1,
                    "Red's cancelled cast ships: AgentView._named_cast.player1 = " .. tostring(nc.player1)
                )
            end
        )

        it("Z3b. Red's stale spell-drop capture never ships while Blue casts its own copy", function()
            red_activation()
            Bridge._pending_spell_drop = { guid = "abc123", player_key = "player1", card_name = SECRET_HAND }
            blue_after_red()
            blue_own_cast_prompt()
            local t = SN.capture({ seat = "player2" })
            local p = root_of(t, "Bridge._pending_spell_drop")
            assert.is_nil(
                p,
                "Red's stale capture ships: " .. tostring(p and p.player_key) .. " " .. tostring(p and p.card_name)
            )
        end)

        it("Z3c. Red's stale cast plan never ships while Blue casts its own copy", function()
            red_activation()
            Bot._cast_plan = { pk = "player1", card_name = SECRET_HAND, point_plan = { unit_pick = "T" } }
            blue_after_red()
            blue_own_cast_prompt()
            local t = SN.capture({ seat = "player2" })
            local p = root_of(t, "Bot._cast_plan")
            assert.is_nil(p, "Red's stale plan ships: " .. tostring(p and p.pk) .. " " .. tostring(p and p.card_name))
        end)

        it("Z3d (control, no collision): the same stale plan is withheld when nothing names the card", function()
            red_activation()
            Bot._cast_plan = { pk = "player1", card_name = SECRET_HAND, point_plan = { unit_pick = "T" } }
            blue_after_red()
            local t = SN.capture({ seat = "player2" })
            assert.is_nil(root_of(t, "Bot._cast_plan"))
        end)
    end
)

describe("R5 G-C -- no text of the bridge reaches the chat or the bridge's own record", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    for _, case in ipairs({
        { code = "needs_engine", want = "this decision needs the live engine" },
        { code = "zz_unknown", want = "the bridge could not build it" },
    }) do
        it("GC1 (" .. case.code .. "). the refusal's free text is never shown; its code is mapped", function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            reply(last("/snapshot"), 200, { ok = false, fallback = true, why = "SECRET FREE TEXT", code = case.code })
            local b = bot_told()
            assert.is_table(b, trail())
            assert.are.equal(case.want, b.reason)
            for _, l in ipairs(said) do
                assert.is_nil(l:find("SECRET FREE TEXT", 1, true), l)
            end
        end)
    end
end)

describe("R5 G-D -- the reply decode budgets by bytes", function()
    it("Z6 (REVIEW5A, ported). one step never does unbounded work (a single string of 42K escapes)", function()
        local body = string.rep(string.char(92) .. "u0041", 42000)
        local s = '{"ok":true,"why":"' .. body .. '"}'
        assert(#s <= AgentLink.MAX_REPLY)
        local dec = AgentLink.decode_async(s)
        local worst, steps, total = 0, 0, 0
        local done, v = false, nil
        -- (amended, S178 round 8, M-F: the wall-clock mean "< 0.5 ms" measured the machine; each step's work is now
        -- the count of Lua VM instructions it runs, read with a count hook every 1000: 16 k a step measured, bound
        -- 40 k, the same on any load)
        while not done do
            local k = 0
            debug.sethook(function()
                k = k + 1
            end, "", 1000)
            done, v = dec.step()
            debug.sethook()
            total = total + k
            steps = steps + 1
            if k > worst then
                worst = k
            end
        end
        print(string.format("Z6 %d steps, %d k instructions, the worst step %d k", steps, total, worst))
        assert.is_true(worst < 40, worst .. " k instructions in one step")
        assert.is_true(steps >= #s / AgentLink.DECODE_BYTES, "never more than DECODE_BYTES of the text a step")
        assert.are.equal(string.rep("A", 42000), v.why, "the same value")
    end)

    it("GD1. any byte budget gives AL.decode's values and refusals (keys, strings and escapes cut anywhere)", function()
        local texts = {
            '{"a":"xyz","bb":[1,2,{"c":"q\\"r\\\\s\\u00e9"}],"long key name here":"value \\n two"}',
            '["' .. string.rep("ab", 300) .. '",{"' .. string.rep("k", 50) .. '":true,"n":null,"f":false},-1.5e3]',
            '{"x":"unterminated}',
            '{"a":1,}',
            '{"a":"\\q"}',
            '"just a string"',
            '{"a":[]} trailing',
        }
        local real = AgentLink.DECODE_BYTES
        for _, budget in ipairs({ 1, 2, 3, 5, 7, 13, 64, 4096 }) do
            AgentLink.DECODE_BYTES = budget
            for _, t in ipairs(texts) do
                local dec = AgentLink.decode_async(t, 1)
                local done, v, guard = false, nil, 0
                while not done and guard < 100000 do
                    guard = guard + 1
                    done, v = dec.step()
                end
                assert.is_true(done)
                assert.are.same(AgentLink.decode(t), v, "budget " .. budget .. ": " .. t:sub(1, 40))
            end
        end
        AgentLink.DECODE_BYTES = real
    end)

    it("GD2. a /snapshot reply above AL.MAX_SNAPSHOT_REPLY is refused unread: the bot takes the decision", function()
        local real_code = SN.CODE
        SN.CODE = STAMP
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local big = '{"ok":true,"id":' .. st.id .. ',"pad":"' .. string.rep("x", AgentLink.MAX_SNAPSHOT_REPLY) .. '"}'
        local decoded = false
        stub(AgentLink, "decode_async", function(...)
            decoded = true
            return {
                step = function()
                    return true, nil
                end,
            }
        end)
        reply(last("/snapshot"), 200, big)
        SN.CODE = real_code
        assert.is_false(decoded, "never decoded")
        local b = bot_told()
        assert.is_table(b, trail())
        assert.are.equal("the bridge's reply is too large", b.reason)
    end)
end)

describe("R5 G-G -- one owner per path", function()
    it("GG1. no write-back path is mirror-owned, but for the listed TTS-owned fields", function()
        local bad = {}
        for path, w in pairs(SN.SHAPES) do
            for _, m in ipairs(SN.MIRROR_OWNED) do
                if path == m or path:sub(1, #m + 1) == m .. "." then
                    if type(w) == "table" and w.mode == "fields" then
                        for f in pairs(w.shape.f or {}) do
                            if not SN.TTS_OWNED_FIELDS[path .. "." .. f] then
                                bad[#bad + 1] = path .. "." .. f
                            end
                        end
                    else
                        bad[#bad + 1] = path
                    end
                end
            end
        end
        table.sort(bad)
        assert.are.same({}, bad)
    end)

    it("GG0. SN.restore adopts the TTS-owned fields after the mirror's own memories are put back", function()
        local src = assert(io.open("lua/agent_snapshot.lua")):read("*a")
        local i = src:find("SN.owned_last = SN.owned_put(stash", 1, true)
        local j = src:find("SN.adopt_tts_owned(g)", i or 1, true)
        assert.is_truthy(i and j and j - i < 200, "adopted right after owned_put")
    end)

    it("GG2. the mirror takes TTS's staged_idx at every load, whatever its own memory held", function()
        AgentView.install("player2")
        AgentView.cur = AgentView.cur or {}
        AgentView.cur.staged_idx = 3
        local text = SN.capture({ seat = "player2", facts = false })
        -- the mirror's own memory says 7 (a reply TTS refused and took back)
        AgentView.cur.staged_idx = 7
        local g = SN.decode(text)
        assert.are.equal(3, g.roots["~staged_idx"])
        SN.adopt_tts_owned(g) -- (SN.restore's step, run alone: a whole restore in this process replaces its Bot)
        assert.are.equal(3, AgentView.cur.staged_idx)
        AgentView.cur.staged_idx = nil
        g = SN.decode(SN.capture({ seat = "player2", facts = false }))
        AgentView.cur.staged_idx = 7
        SN.adopt_tts_owned(g)
        assert.is_nil(AgentView.cur.staged_idx, "none in TTS: none in the mirror")
    end)
end)

describe("R5 G-H -- the VM token", function()
    it("GH1. made from the clocks and a counter (two tokens differ; never a table address)", function()
        local a = AgentLink.vm_token()
        AgentLink._vm_n = AgentLink._vm_n + 1
        local b = AgentLink.vm_token()
        assert.are_not.equal(a, b)
        assert.is_truthy(a:match("^%-?[%d%.]+%-[%d%.]+%-%d+$"), a)
        -- AgentLink's own token, not AgentSnapshot.VM: a spec that reloads agent_snapshot after agent_link leaves
        -- the snapshot module on its load-time fallback, and a table address prints "0x" on Linux only.
        assert.is_truthy(tostring(AgentLink.VM):match("^%-?[%d%.]+%-[%d%.]+%-%d+$"), tostring(AgentLink.VM))
    end)
end)

describe("R5 G-E -- every record shape names its required fields", function()
    it(
        "GE1. each writable record shape declares `need` (the fields the TTS code reading it cannot do without)",
        function()
            local missing = {}
            for path, w in pairs(SN.SHAPES) do
                if type(w.shape) == "table" and w.shape.f ~= nil and type(w.shape.need) ~= "table" then
                    missing[#missing + 1] = path
                end
            end
            table.sort(missing)
            assert.are.same({}, missing)
        end
    )

    it("GE2. a record missing a required field is refused whole (Bot._dp_kept without its names)", function()
        local ok, why = SN.apply_writeback({
            v = 4,
            seq = 1,
            w = { ["Bot._dp_kept.player2"] = { root = { r = 1 }, tabs = { { { "round", "epoch" }, { 2, 1 } } } } },
        }, "player2", {})
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find("without its field names", 1, true), tostring(why))
    end)
end)

describe("R5 L5 -- the permanent per-step timers", function()
    local real_code
    local t = 0
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
        AgentLink.perf_reset()
        -- a clock that moves 1 ms per read (the busted mock has no fine clock)
        stub(AgentLink, "perf_clock", function()
            t = t + 0.001
            return t
        end)
    end)
    after_each(function()
        SN.CODE = real_code
        AgentLink.perf_reset()
    end)

    it("P1. a mirrored decision times the capture's frames, the post and each reply step, by decision type", function()
        pair_mirror(STAMP, true)
        blue_menu()
        -- real frames (as TTS runs them): each queued step runs on its own
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        local function drain()
            local guard = 0
            while #q > 0 and guard < 5000 do
                guard = guard + 1
                table.remove(q, 1)()
            end
        end
        tick()
        drain()
        local st = Bot.remote_status()
        local rec = the_rows()
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        drain()
        for _, k in ipairs({
            "capture.freeze",
            "capture.encode",
            "capture.finish",
            "post",
            "reply.decode",
            "reply.rows",
            "reply.shown",
        }) do
            assert.is_table(AgentLink.perf[k], k .. " was not timed: " .. AgentLink.perf_report())
            assert.is_true(AgentLink.perf[k].n >= 1)
        end
        assert.are.equal("action_choose_action", AgentLink.perf["post"].worst[1][2])
        local r = AgentLink.perf_report()
        assert.is_string(r)
        assert.is_truthy(r:find("reply.decode n=", 1, true), r)
    end)

    it("P2. the tick is split by seat: the agent seat's item, the handover bot, the other seat's bot", function()
        pair_mirror(STAMP, true)
        blue_menu()
        assert.are.equal("remote", AgentLink.tick_tag(), "Blue's decision with Blue remote")
        AgentLink.tick_end(AgentLink.perf_t0(), "remote", "remote")
        AgentLink.tick_end(AgentLink.perf_t0(), "remote", "answered")
        State.pending_decision = { type = "x", player_key = "player1" }
        assert.are.equal("other", AgentLink.tick_tag())
        AgentLink.tick_end(AgentLink.perf_t0(), "other", "answered")
        assert.are.equal(1, AgentLink.perf["tick.remote"].n)
        assert.are.equal(1, AgentLink.perf["tick.handover"].n)
        assert.are.equal(1, AgentLink.perf["tick.other"].n)
        -- the bot's timer loop reads the hook (lua/bot.lua Bot._on_timer)
        local src = assert(io.open("lua/bot.lua")):read("*a")
        local i = src:find("function Bot._on_timer", 1, true)
        local j = src:find("al.tick_end", i, true)
        assert.is_truthy(i and j and j - i < 900)
    end)

    it("P3. never in a saved game: onSave carries no timer", function()
        AgentLink.perf_add("capture.freeze", 12.5, "action_choose_action")
        local saved = onSave()
        assert.is_nil(tostring(saved):find("capture.freeze", 1, true))
        assert.is_nil(tostring(saved):find("perf", 1, true))
    end)

    it("P4. the worst five are kept, largest first", function()
        for i = 1, 9 do
            AgentLink.perf_add("x", i, "t" .. i)
        end
        local w = AgentLink.perf.x.worst
        assert.are.equal(5, #w)
        assert.are.equal(9, w[1][1])
        assert.are.equal(5, w[5][1])
        assert.are.equal(45, AgentLink.perf.x.total)
        assert.are.equal(9, AgentLink.perf.x.max)
    end)

    it("P5. the game's end sends the report to the bridge", function()
        pair_mirror(STAMP, true)
        AgentLink.perf_add("tick.other", 3, "x")
        State.game_result = { winner = "player1", reason = "test" }
        AgentLink._game_over()
        local bye = nil
        for _, j in ipairs(AgentLink.queue) do
            if j.route == "/bye" then
                bye = j.body
            end
        end
        for _, r in ipairs(all("/bye")) do
            bye = r.body
        end
        assert.is_table(bye, trail())
        assert.is_truthy(tostring(bye.perf):find("tick.other n=1", 1, true), tostring(bye.perf))
        State.game_result = nil
    end)
end)

describe("R5 W4 -- a capture of a refused decision re-sent never outlives the answer that took it", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "RC1. refused, re-sent, then answered while the re-send is captured: the stale capture is never posted",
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
            -- an answer the engine refuses: the same decision, sent again (a new capture, over frames)
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "99" })
            local n_snap = #all("/snapshot")
            tick()
            local st2 = Bot.remote_status()
            -- the capture has begun (its frames queued); the agent's next answer lands first and is taken. Its delivery
            -- takes frames (a carried piece: live04's terrain placement): the decision stays in front meanwhile
            stub(Bot, "_act", function() end)
            -- (amended, S178 round 6 part two, REVIEW6B J-D / F1: a re-sent decision is waited for like a first send:
            -- the answer PARKS until the re-send's reply is shown, so the capture is no longer stale and IS posted;
            -- the round-5 assertion "the second answer was taken" at once encoded the F1 defect. The stale-capture
            -- checks themselves are covered per term by s178_r6b JD4 / JD5, an answer taken by another path)
            reply(last("/poll"), 200, { kind = "answer", id = st2.id, gen = st2.gen, code = "1" })
            assert.are.equal(0, Bot._remote.answers, "the answer to the re-send waits for its body")
            assert.is_table(AgentLink.mirror_parked, "parked")
            local guard = 0
            while #q > 0 and guard < 5000 do
                guard = guard + 1
                table.remove(q, 1)()
            end
            for _ = 1, 10 do
                local o = open("/delivered")
                if #o == 0 then
                    break
                end
                reply(o[1], 200, { ok = true })
                while #q > 0 do
                    table.remove(q, 1)()
                end
            end
            local s2 = last("/snapshot")
            assert.is_table(s2, "the re-send's capture was posted: " .. trail())
            assert.is_true(#all("/snapshot") > n_snap)
            reply(s2, 200, rows_reply(st2, rec))
            while #q > 0 and guard < 10000 do
                guard = guard + 1
                table.remove(q, 1)()
            end
            assert.are.equal(1, Bot._remote.answers, "the parked answer ran once the re-send was shown")
            assert.are.equal(0, AgentLink.stats.bot_decided or 0)
        end
    )
end)

describe("R5 G-F -- default-deny inside the shipped records, and the runtime audit", function()
    after_each(function()
        if State.units and State.units.R then
            State.units.R.zz_note = nil
        end
        if AgentView.J then
            AgentView.J.zz_note = nil
        end
        Bot._M7.ZZ_SEEN = nil
        SN.unruled = {}
    end)

    it("Z5b (REVIEW5A, ported). a new field inside a shipped record (a unit, the journal) never ships", function()
        AgentView.install("player2")
        red_activation()
        State.units.R.zz_note = SECRET_HAND
        AgentView.J.zz_note = { SECRET_HAND }
        local t = SN.capture({ seat = "player2" })
        assert.is_nil(t:find(SECRET_HAND, 1, true), "ships at " .. where(t, SECRET_HAND))
        -- listed (the mirror traps a read of it) and counted by the runtime audit
        local g = SN.decode(t)
        local out = SN.materialize(g)
        local w = {}
        for _, p in ipairs(out["~withheld"] or {}) do
            w[p] = true
        end
        assert.is_true(w["State.units.R.zz_note"], "listed")
        assert.is_true(w["AgentView.J.zz_note"], "listed")
        assert.is_truthy(SN.unruled["State.units.R.zz_note"])
        assert.is_truthy(SN.unruled["AgentView.J.zz_note"])
    end)

    it("GF1. the listed fields still ship (a unit's card, health, position; the journal's cursor and lines)", function()
        AgentView.install("player2")
        red_activation()
        local out = SN.materialize(SN.decode(SN.capture({ seat = "player2" })))
        local u = out["State.units"] and out["State.units"].R
        assert.is_table(u)
        assert.are.equal(RAIDER, u.card_name)
        assert.is_number(u.health)
        assert.is_table(u.position)
        assert.is_nil(next(SN.unruled), "nothing unruled in a plain game state")
    end)

    it("GF1b (S190). a roll with no on_attack_result after it (a retaliation) leaves nothing unruled", function()
        AgentView.install("player2")
        red_activation()
        -- a scored attack that fires no on_attack_result (a retaliation, a skill attack): its roll is journaled
        Combat.resolve_attack("T", "R", "melee", 12, { retaliation = true })
        local out = SN.materialize(SN.decode(SN.capture({ seat = "player2" })))
        assert.is_table(out["AgentView.J"] or out["AgentView.J.lines"] or out, "PRECONDITION: a capture")
        -- catches: the pending roll kept as a journal field (AgentView.J.last_roll), outside the allow-list
        assert.is_nil(next(SN.unruled), "nothing unruled after a retaliation roll")
        assert.is_nil(rawget(AgentView.J, "last_roll"))
    end)

    it("Z5a (REVIEW5A, ported). a runtime UPPER_CASE data field of a Bot module table never ships a secret", function()
        red_activation()
        Bot._M7.ZZ_SEEN = { player1 = SECRET_HAND }
        local t = SN.capture({ seat = "player2" })
        assert.is_nil(t:find(SECRET_HAND, 1, true), "ships at " .. where(t, SECRET_HAND))
    end)
end)

-- REVIEW5B repros, ported (each asserts the safe outcome)
describe("REV5B handover", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("H1. the bot takes ONE decision: the next decision the engine raises goes to the agent", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        reply(last("/snapshot"), 200, { ok = false, fallback = true, why = "x" })
        reply(last("/decided_by_bot"), 200, { ok = true })
        assert.is_table(Bot._remote.once, "fixture: handed to the bot")
        -- the engine raises the seat's next decision (a NEW table), R.once left as the handover left it
        State.pending_decision = nil
        Phases._prompt_action()
        local sends = Bot._remote.sends
        local snaps = #all("/snapshot")
        tick()
        assert.is_true(Bot._remote.sends > sends, "the next decision was taken by the bot too: " .. trail())
        assert.is_true(#all("/snapshot") > snaps, "no capture for the next decision: " .. trail())
    end)

    it(
        "H2. a reply step whose frame callback never comes (the capture's own failure class) never holds the seat",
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
            -- frame 1 (the decode) ran inline; the next frame's callback is lost (a CLR fault skipped Wait.frames)
            q = {}
            for _ = 1, 400 do
                AgentLink.pump()
                tick()
            end
            local cur = Bot._remote.cur
            local installed = cur and cur.id == st.id and cur.options ~= nil and not cur.rows_pending
            local handed = Bot._remote.once ~= nil or (AgentLink.stats.bot_decided or 0) > 0
            assert.is_true(
                installed or handed,
                "400 pumps later the item still waits for rows nobody builds: " .. trail()
            )
        end
    )
end)

describe("R5 H-I -- no weak table is relied on (MoonSharp keeps weak keys)", function()
    it("HI1. the named-function map keeps what the last freeze met, and drops the rest", function()
        local keep = Events.named("stat_add", { "T", "acc", 1 })
        local n0 = Events.named_count()
        for i = 1, 50 do
            Events.named("stat_add", { "T", "acc", i })
        end
        assert.are.equal(n0 + 50, Events.named_count())
        Events.named_prune() -- (made since the last prune: kept)
        Events.named_of(keep) -- the next freeze meets this one only
        Events.named_prune()
        assert.is_table(Events.named_of(keep))
        assert.is_true(Events.named_count() <= 1 + 1, "bounded: " .. Events.named_count())
    end)

    it("HI2. the recipe map is emptied per item; the anchor identity map holds this capture's anchors only", function()
        for _ = 1, 30 do
            Bot.recipe("skip_terrain", "player2")
        end
        assert.is_true(Bot.recipe_count() >= 30)
        Bot.recipe_reset()
        assert.are.equal(0, Bot.recipe_count())
        blue_menu()
        SN.anchor_records("player2")
        local n1 = 0
        for _ in pairs(SN._pid) do
            n1 = n1 + 1
        end
        for _ = 1, 20 do
            State.current_activation = { unit_id = "T" } -- a new anchor table each time
            SN.anchor_records("player2")
        end
        local n2 = 0
        for _ in pairs(SN._pid) do
            n2 = n2 + 1
        end
        assert.is_true(n2 <= n1 + 1, "bounded: " .. n1 .. " -> " .. n2)
    end)
end)

describe("R5 H-G -- the freeze runs in a frame of its own", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("HG1. the sink (Bot.tick) starts no capture step; the freeze never follows the index's last slice", function()
        pair_mirror(STAMP, true)
        blue_menu()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        tick()
        local pend = AgentLink.mirror_pending
        assert.is_table(pend)
        assert.is_nil(pend.job, "no capture work inside the sink")
        -- the index unbuilt: the step that finishes it returns without freezing
        AgentSnapshot.reset_fn_index()
        local job = SN.begin({ seat = "player2" })
        local guard = 0
        while not SN.index_ready() and guard < 10000 do
            guard = guard + 1
            local was = SN.index_ready()
            SN.step(job, SN.SLICE_ENTRIES)
            if not was then
                assert.is_falsy(job.frozen, "frozen in the step of an index slice")
            end
        end
        SN.step(job, SN.SLICE_ENTRIES)
        assert.is_true(job.frozen)
    end)
end)

describe("R5 H-E -- after a handover the mirror's plan memories start again (history stays)", function()
    it("HE1. the plan memories go back to their boot values; the view's history is kept", function()
        SN.owned_boot()
        local boot_lock = Bot._PP.goal_lock
        Bot._PP.goal_lock = { M1 = { goal = "husk_3" } }
        Bot._route_hint = { M1 = "x" }
        AgentView.husk_seen = { husk_1 = true }
        SN.owned_reset_plans()
        assert.are.same(boot_lock, Bot._PP.goal_lock)
        assert.is_nil(Bot._route_hint and Bot._route_hint.M1)
        assert.is_true(AgentView.husk_seen.husk_1, "plain history stays")
        AgentView.husk_seen = {}
    end)
end)

describe(
    "R5 cover (REVIEW5B L6 / L7): the per-frame bounds by fixed numbers, not by the constants themselves",
    function()
        it("CV1. 3000 small values decode over at least 5 steps (at most 600 values a step)", function()
            local parts = {}
            for i = 1, 3000 do
                parts[i] = tostring(i)
            end
            local dec = AgentLink.decode_async("[" .. table.concat(parts, ",") .. "]")
            local steps, done, v = 0, false, nil
            while not done do
                steps = steps + 1
                done, v = dec.step()
            end
            assert.are.equal(3000, #v)
            assert.is_true(steps >= 5, "steps " .. steps)
            assert.is_true(AgentLink.DECODE_NODES <= 600 and AgentLink.DECODE_BYTES <= 4096)
        end)

        it("CV2. at most 40 rows are rebuilt in one frame (the install bound)", function()
            assert.is_true(AgentLink.ROWS_PER_FRAME <= 40 and AgentLink.ROWS_PER_FRAME >= 1)
        end)
    end
)

describe("R5 cover for the round-5 mutations that survived the first run", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
        Bot._M7.ZZ_SEEN = nil
        AgentView._looked_still = nil
    end)

    it("L1d. two query write-backs before the reply: the NEWEST waits and stands (each is cumulative)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local serial = AgentLink.mirror_serial
        local rec = the_rows()
        reply(last("/poll"), 200, {
            kind = "idle",
            writebacks = { { id = st.id, serial = serial, wb = cursor_wb(2, 22) } },
        })
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            code = "1",
            writebacks = { { id = st.id, serial = serial, wb = cursor_wb(3, 33) } },
        })
        reply(last("/snapshot"), 200, rows_reply(st, rec, serial, '"AgentView.J.cursor.player2":' .. SN.graph_text(11)))
        assert.is_nil(bot_told(), trail())
        assert.are.equal(33, AgentView.J.cursor.player2)
    end)

    it("GFc. a runtime UPPER_CASE field of a Bot module table not keyed by a seat never ships", function()
        SN.baseline() -- (the mod's onLoad takes it: the load-time constants)
        red_activation()
        Bot._M7.ZZ_SEEN = { secret = SECRET_HAND }
        local t = SN.capture({ seat = "player2" })
        assert.is_nil(t:find(SECRET_HAND, 1, true), "ships at " .. where(t, SECRET_HAND))
    end)

    it("W2c. the looked-at facts the mirror holds are the ones it reads (and TTS reads its deck)", function()
        State.players.player2.deck = { "A", "B" }
        assert.is_true(AgentView.looked_still("player2", 1, "A"))
        assert.is_false(AgentView.looked_still("player2", 1, "B"))
        AgentView._looked_still = "01"
        assert.is_false(AgentView.looked_still("player2", 1, "A"))
        assert.is_true(AgentView.looked_still("player2", 2, "zz"))
    end)
end)

describe("R5 X2 -- an answer right after the rows install never takes back the decision's write-back", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "SH1. rows installed, the answer lands in the next frame: the journal cursor the body was built with stands",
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
            -- run frames until the rows are in (step 3), then the answer before the next frame
            local guard = 0
            while #q > 0 and guard < 50 and Bot._remote.cur and Bot._remote.cur.rows_pending do
                guard = guard + 1
                table.remove(q, 1)()
            end
            assert.is_falsy(Bot._remote.cur.rows_pending, "fixture: the rows are installed")
            reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
            while #q > 0 and guard < 200 do
                guard = guard + 1
                table.remove(q, 1)()
            end
            assert.are.equal(77, AgentView.J.cursor.player2, "the write-back was taken back after the agent answered")
            assert.is_nil(bot_told())
        end
    )
end)
