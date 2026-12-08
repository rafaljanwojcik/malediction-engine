-- luacheck: ignore
-- S178 round 4: the session owner's design calls F-A..F-H and E-A..E-E (REVIEW4A/4B_findings.txt), spec first, and the
-- review-4 repros ported (each asserts the SAFE outcome). Set-up copied from the reviewers' specs.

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

-- =========================================================================
-- F-D: what crosses shrinks to what code inside TTS reads (REPORT_round4.txt, the census)
-- =========================================================================
describe("R4 F-D -- the mirror's own memories", function()
    after_each(function()
        AgentView.cur = { item = nil, id = 0 }
        AgentView.mastery_hist = {}
        Bot._PP.act_from, Bot._PP.goal_lock = {}, {}
        Bot._level_hits = {}
        SN._owned_vm = nil
    end)

    it("FD1. a capture never ships a mirror-owned memory (view or bot memory of the seat)", function()
        blue_snapshot()
        AgentView.cur.list = { { label = "SECRET_CUR" } }
        AgentView.C.log = { "SECRET_LOG" }
        AgentView.mastery_hist[7] = { player1 = "SECRET_MH" }
        Bot._PP.act_from.T = { x = 1, z = 2, sig = "SECRET_ACT" }
        Bot._PP.goal_lock.T = { sig = "SECRET_LOCK" }
        Bot._level_hits.player2 = { SECRET_HITS = 1 }
        Bot._route_read = { T = { key = "SECRET_ROUTE" } }
        local t = SN.capture({ seat = "player2" })
        for _, s in ipairs({
            "SECRET_CUR",
            "SECRET_LOG",
            "SECRET_MH",
            "SECRET_ACT",
            "SECRET_LOCK",
            "SECRET_HITS",
            "SECRET_ROUTE",
        }) do
            assert.is_nil(t:find(s, 1, true), s .. " ships at " .. where(t, s))
        end
        local g = SN.decode(t)
        assert.is_nil(g.roots["AgentView.cur"])
        assert.is_nil(g.roots["AgentView.C"])
        assert.is_string(g.roots["~vm"], "the VM token ships")
        Bot._route_read = {}
    end)

    it("FD2. a write-back to a mirror-owned path is refused: nothing of it is written", function()
        blue_snapshot()
        for _, path in ipairs({
            "AgentView.mastery_hist",
            "AgentView.C",
            "Bot._PP.goal_lock",
            "Bot._PP.act_from",
            "Bot._level_hits.player2",
            "Bot._route_read",
            "AgentView._stage_no",
        }) do
            local wb = { v = 4, seq = 1, w = { [path] = { root = { r = 1 }, tabs = { { {}, {} } } } } }
            local ok, why = SN.apply_writeback(wb, "player2", {})
            assert.is_false(ok, path)
            assert.truthy(tostring(why):find("no write-back may touch", 1, true), path .. ": " .. tostring(why))
        end
        -- cur: only the staged unit index (AV.values reads it)
        local ok, why = SN.apply_writeback({
            v = 4,
            seq = 1,
            w = { ["AgentView.cur"] = { fields = { list = { root = { r = 1 }, tabs = { { {}, {} } } } } } },
        }, "player2", {})
        assert.is_false(ok, tostring(why))
        local ok2, why2 = SN.apply_writeback(
            { v = 4, seq = 1, w = { ["AgentView.cur"] = { fields = { staged_idx = { root = 2, tabs = {} } } } } },
            "player2",
            {}
        )
        assert.is_true(ok2, tostring(why2))
        assert.are.equal(2, AgentView.cur.staged_idx)
    end)

    ---A new load, as SN.restore makes it: every table of the state new (copies), the memories it does not carry gone.
    local function next_load()
        local function copy(v, seen)
            if type(v) ~= "table" then
                return v
            end
            seen = seen or {}
            if seen[v] then
                return seen[v]
            end
            local c = {}
            seen[v] = c
            for k, x in pairs(v) do
                c[copy(k, seen)] = copy(x, seen)
            end
            return setmetatable(c, getmetatable(v))
        end
        local seen = {}
        State.units = copy(State.units, seen)
        State.current_activation = copy(State.current_activation, seen)
        Bot._remote.cur = copy(Bot._remote.cur, seen)
        for _, p in ipairs(SN.MIRROR_OWNED) do
            local parent, k = p:match("^(.+)%.([%w_]+)$")
            SN.path_get(parent)[k] = nil
        end
    end

    it(
        "FD3. across a load the mirror keeps its own memories, their identity tokens re-bound to the new load",
        function()
            blue_snapshot()
            local act0 = State.current_activation
            Bot._PP.goal_lock.T = {
                act = act0,
                game = State.units,
                goal = { position = State.units.T.position, kind = "x" },
                sig = "s",
            }
            AgentView.mastery_hist[2] = { player1 = 1, player2 = 2 }
            AgentView.cur.full_item = Bot._remote.cur.item
            -- the identities TTS ships with each capture (the same tables of TTS: the same numbers)
            local recs = SN.anchor_records("player2")
            SN._anchor_pid = (SN.anchor_pids(recs, "player2"))
            local stash = SN.owned_stash("player2")
            next_load()
            assert.are_not.equal(act0, State.current_activation, "fixture: a new activation table")
            SN._owned_vm = SN.VM
            SN.owned_put(stash, SN.VM, recs)
            local gl = Bot._PP.goal_lock.T
            assert.is_table(gl, "the goal lock is kept")
            assert.are.equal(State.current_activation, gl.act, "the activation token re-bound")
            assert.are.equal(State.units, gl.game, "the units token re-bound")
            assert.are.equal(State.units.T.position, gl.goal.position, "the unit position token re-bound")
            assert.are.same({ player1 = 1, player2 = 2 }, AgentView.mastery_hist[2])
            assert.are.equal(Bot._remote.cur.item, AgentView.cur.full_item, "the item token re-bound")
        end
    )

    it(
        "FD3b. an identity token TTS replaced (another activation, a moved-down staged entry) is never confused",
        function()
            blue_snapshot()
            local act1 = State.current_activation
            Bot._PP.goal_lock.T = { act = act1, sig = "old activation" }
            State.deploy_state = State.deploy_state or {}
            local ea, eb = { card_name = "A" }, { card_name = "B" }
            State.deploy_state.staged = { player2 = { ea, eb } }
            AgentView._stage_no = setmetatable({ [ea] = 1, [eb] = 2 }, { __mode = "k" })
            local recs = SN.anchor_records("player2")
            SN._anchor_pid = (SN.anchor_pids(recs, "player2"))
            local stash = SN.owned_stash("player2")
            -- TTS: the activation ended and another began (a new table: a new identity); entry A was placed, B moved to 1
            State.current_activation = { unit_id = "T", ap = 2 }
            State.deploy_state.staged = { player2 = { eb } }
            local recs2 = SN.anchor_records("player2")
            -- the mirror's next load: copies of those tables, under the identities TTS shipped
            local function copy(t)
                local c = {}
                for k, v in pairs(t) do
                    c[k] = v
                end
                return c
            end
            local act2c, ebc = copy(State.current_activation), copy(eb)
            State.current_activation = act2c
            State.deploy_state.staged = { player2 = { ebc } }
            AgentView._stage_no, Bot._PP.goal_lock = nil, nil
            SN._owned_vm = SN.VM
            SN.owned_put(stash, SN.VM, recs2)
            assert.are.equal(
                act1,
                Bot._PP.goal_lock.T.act,
                "the ended activation's table stays (it is no longer current)"
            )
            assert.are_not.equal(State.current_activation, Bot._PP.goal_lock.T.act)
            assert.are.equal(2, AgentView._stage_no[ebc], "entry B keeps its number (never A's, at its old index)")
            State.deploy_state.staged = nil
            AgentView._stage_no = setmetatable({}, { __mode = "k" })
        end
    )

    it("FD4. a snapshot from another VM (a TTS load) starts the mirror's own memories again", function()
        blue_snapshot()
        SN.owned_boot()
        AgentView.mastery_hist[3] = { player1 = 9, player2 = 9 }
        local stash = SN.owned_stash("player2")
        next_load()
        SN._owned_vm = SN.VM
        SN.owned_put(stash, "another-vm")
        assert.is_table(AgentView.mastery_hist, "its boot value")
        assert.is_nil(AgentView.mastery_hist[3], "a TTS load starts the memory again")
        assert.is_table(AgentView.cur)
    end)

    it("FD5. the unit codes the mirror assigns reach TTS's answer decoder (AgentView.codes crosses)", function()
        blue_snapshot()
        local saved_codes = AgentView.codes
        AgentView.codes = { unit = {}, n_own = 0, n_opp = 0 }
        local wb = '{"v":4,"seq":1,"w":{"AgentView.codes":'
            .. SN.graph_text({
                unit = { T = "M1", R = "E1" },
                n_own = 1,
                n_opp = 1,
            })
            .. "}}"
        local ok, why = SN.apply_writeback(wb, "player2", {})
        assert.is_true(ok, tostring(why))
        local v = AgentView.decode_value({ target_id = "E1" })
        assert.are.equal("R", v and v.target_id)
        -- a code table of another shape is refused
        local bad = '{"v":4,"seq":2,"w":{"AgentView.codes":' .. SN.graph_text({ unit = { T = { "x" } } }) .. "}}"
        assert.is_false((SN.apply_writeback(bad, "player2", { seq = 1 })))
        AgentView.codes = saved_codes
    end)
end)

-- =========================================================================
-- F-F: the function index walks the definition tables to full depth (numeric keys too)
-- =========================================================================
describe("R4 F-F -- every function under the definitions has a name", function()
    local SEVEN = {
        "Answer the Call",
        "Dimension Breach",
        "Landshift",
        "Mind Harvest",
        "Rush of Salvation",
        "Telekinesis",
        "Trample Through",
    }

    it("FF1 (REV4B R6). every spell slot position_filter is shippable by name", function()
        SN.prepare()
        local missing = {}
        for card, def in pairs(Spells.DEFINITIONS) do
            for i, sl in ipairs(type(def.target_slots) == "table" and def.target_slots or {}) do
                if
                    type(sl) == "table"
                    and type(sl.position_filter) == "function"
                    and not SN.fn_name(sl.position_filter)
                then
                    missing[#missing + 1] = card .. "[" .. i .. "]"
                end
            end
        end
        table.sort(missing)
        assert.are.equal(0, #missing, "closure stubs: " .. table.concat(missing, ", "))
    end)

    it("FF2. every function reachable from the REAL definition and registry tables has a name that finds it", function()
        SN.prepare()
        local roots = {
            ["Spells.DEFINITIONS"] = Spells.DEFINITIONS,
            ["APSkills.DEFINITIONS"] = APSkills.DEFINITIONS,
            ["Templates.DEFINITIONS"] = Templates.DEFINITIONS,
            ["StatMods.DEFINITIONS"] = StatMods.DEFINITIONS,
            ["Legacies._handlers"] = Legacies._handlers,
            ["Legacies._DAMAGE_EFFECTS"] = Legacies._DAMAGE_EFFECTS,
            ["Events.RECIPES"] = Events.RECIPES,
            ["Bot.RECIPES"] = Bot.RECIPES,
        }
        local bad, n = {}, 0
        local seen = {}
        local function walk(t, path)
            if seen[t] or getmetatable(t) ~= nil then
                return
            end
            seen[t] = true
            for k, v in pairs(t) do
                local seg = type(k) == "number" and ("[" .. k .. "]") or ("." .. tostring(k))
                if type(v) == "function" then
                    n = n + 1
                    local name = SN.fn_name(v)
                    if not name or SN.path_get(name) ~= v then
                        bad[#bad + 1] = path .. seg .. " -> " .. tostring(name)
                    end
                elseif type(v) == "table" then
                    walk(v, path .. seg)
                end
            end
        end
        for p, t in pairs(roots) do
            assert.is_table(t, p)
            walk(t, p)
        end
        table.sort(bad)
        assert.is_true(n > 100, "fixture: functions found " .. n)
        assert.are.equal(0, #bad, #bad .. " of " .. n .. ": " .. table.concat(bad, "; ", 1, math.min(#bad, 8)))
    end)

    it("FF3. the seven R6 spells' position probes travel by name and answer alike on the far side", function()
        SN.prepare()
        SN._boot_fn = nil
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER)
        for _, card in ipairs(SEVEN) do
            local def = Spells.DEFINITIONS[card]
            assert.is_table(def, card)
            for i, sl in ipairs(def.target_slots or {}) do
                if type(sl) == "table" and type(sl.position_filter) == "function" then
                    local check = Events.named("spell_position_check", {
                        slot = sl,
                        answers = { { target_id = "T" } },
                        per_slot = { { target_id = "T" } },
                        pk = "player2",
                    })
                    State.pending_decision = {
                        type = "action_select_spell_slot_position",
                        player_key = "player2",
                        context = { card_name = card, check = check },
                    }
                    local text = SN.capture({ seat = "player2" })
                    local g = SN.decode(text)
                    local vals, _, counts = SN.materialize(g)
                    assert.are.equal(0, counts.stubs, card .. "[" .. i .. "]: a closure stub shipped")
                    local d = vals["State.pending_decision"]
                    local fc = d.context.check
                    assert.is_function(fc, card)
                    for _, pt in ipairs({ { 0, 1, 0 }, { 3, 1, 0 }, { 6, 1, 2 }, { -10, 1, 7 }, { 99, 1, 99 } }) do
                        local a1, b1 = check(pt)
                        local a2, b2 = fc(pt)
                        assert.are.equal(a1, a2, card .. " at " .. pt[1] .. "," .. pt[3])
                        assert.are.equal(b1, b2, card .. " at " .. pt[1] .. "," .. pt[3])
                    end
                end
            end
        end
        State.pending_decision = nil
    end)
end)

-- =========================================================================
-- F-E: the mirror reproduces TTS's handler order exactly
-- =========================================================================
describe("R4 F-E -- handler order", function()
    after_each(function()
        Events.restore(PRISTINE_EVENTS)
        Spells._activation_effects = {}
        State.activation_spell_effects = {}
        State.current_activation = nil
    end)

    it(
        "FE1 (REV4B R4). a spell buff cast after a named handler (Brutal Outburst after Smite's roll) is mirrored",
        function()
            card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("R", "player1", { 10, 1, 0 }, RAIDER)
            State.current_activation = { unit_id = "T", player = "player2" }
            Spells._activation_effects = {}
            State.activation_spell_effects = {}
            Events.on_recipe(
                "on_compute_stat",
                "stat_add",
                { "T", "acc", 2 },
                { source_id = "smite_acc:T", priority = 3 }
            )
            local rec = Spells.arm_activation_effect(
                "damage_and_buff",
                { target_id = "T", buff_stat = "acc", buff_value = 3, spell_name = "Brutal Outburst" }
            )
            assert.is_table(rec, "fixture: the buff is armed")
            local acc_tts = Combat.effective_stat("T", "acc")
            local tts_order = {}
            for _, h in ipairs(Events._sorted_handlers("on_compute_stat")) do
                tts_order[#tts_order + 1] = tostring(h.source_id)
            end
            local list = SN.named_handlers()
            local order = SN.decode(SN.capture({ seat = "player2" })).roots["~order"]
            assert.is_table(order, "the order ships")
            local g = SN.decode(SN.capture({ seat = "player2" }))
            local vals = SN.materialize(g)
            -- the mirror's load (mirror_host.lua Mirror.load): previous activation effects off, rehydrate, install_named
            Events.off("smite_acc:T")
            for _, sid in ipairs(Spells._activation_effects) do
                Events.off(sid)
            end
            Spells._activation_effects = {}
            Spells.rehydrate_activation_effects()
            local ok, why = SN.install_named(list)
            assert.is_true(ok, tostring(why))
            SN.apply_handler_order(vals["~order"])
            local mirror_order = {}
            for _, h in ipairs(Events._sorted_handlers("on_compute_stat")) do
                mirror_order[#mirror_order + 1] = tostring(h.source_id)
            end
            assert.are.same(tts_order, mirror_order, "the same order as TTS")
            assert.are.equal(acc_tts, Combat.effective_stat("T", "acc"))
        end
    )

    it("FE2. handlers registered in another order here take TTS's order (a non-commutative chain)", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        Events.RECIPES.zz_times = function(A, p)
            if type(p) == "table" and p.unit_id == "T" and p.stat_name == "acc" then
                p.value = (p.value or 0) * A[1]
            end
        end
        local function reg(sid, recipe, a)
            Events.on_recipe("on_compute_stat", recipe, a, { source_id = sid, priority = 3 })
        end
        -- TTS: x2 then +5
        reg("zz_a", "zz_times", { 2 })
        reg("zz_b", "stat_add", { "T", "acc", 5 })
        local tts = Combat.effective_stat("T", "acc")
        local order = SN.handler_order()
        -- the mirror registered them the other way round
        Events.off("zz_a")
        Events.off("zz_b")
        reg("zz_b", "stat_add", { "T", "acc", 5 })
        reg("zz_a", "zz_times", { 2 })
        assert.are_not.equal(tts, Combat.effective_stat("T", "acc"), "fixture: the order matters")
        -- (a mirror's own counter far behind TTS's numbers: a later registration still sorts after them)
        Events._seq = 0
        SN.apply_handler_order(order)
        assert.are.equal(tts, Combat.effective_stat("T", "acc"))
        -- a later registration sorts after them, as in TTS
        reg("zz_c", "zz_times", { 10 })
        local last = Events._sorted_handlers("on_compute_stat")
        assert.are.equal("zz_c", last[#last].source_id)
        Events.RECIPES.zz_times = nil
    end)
end)

-- =========================================================================
-- E-B: default-deny at field level for every root that ships
-- =========================================================================
describe("R4 E-B -- every shipped root, field by field", function()
    after_each(function()
        Bot._zz_new = nil
        Bot._PP.zz_new = nil
        Bot._M7.zz_new = nil
        Bot._M5.zz_new = nil
        Phases._zz_new = nil
        Bridge._zz_new = nil
        Bridge._pending_spell_drop = nil
        AgentView.zz_new = nil
        State.pending_decision = nil
        State.current_activation = nil
    end)

    it("EB1. every data field the code writes on a shipped root or a Bot module table has a rule", function()
        local ALIAS = {
            AgentView = { "AgentView", "AB", "AV" },
            Engagement = { "Engagement" },
            Phases = { "Phases" },
            Movement = { "Movement" },
            Bridge = { "Bridge" },
            Placement = { "Placement" },
            Geometry = { "Geometry" },
            Turns = { "Turns" },
            ResolutionStack = { "ResolutionStack" },
            ["Bot._PP"] = { "PP", "Bot._PP" },
            ["Bot._M5"] = { "M5", "Bot._M5" },
            ["Bot._M7"] = { "M7", "Bot._M7" },
            ["Bot._H"] = { "H", "Bot._H" },
            ["Bot._E"] = { "E", "Bot._E" },
            ["Bot._P"] = { "P", "Bot._P" },
            ["Bot._RM"] = { "RM", "Bot._RM" },
            ["Bot._M6S1"] = { "M6S1", "Bot._M6S1" },
            ["Bot._M6S2"] = { "S2", "Bot._M6S2" },
            ["Bot._M6S3"] = { "S3", "Bot._M6S3" },
            ["Bot._M6F2"] = { "F2", "Bot._M6F2" },
        }
        local files = {}
        local order = io.open("lua/_build_order.txt", "r")
        for line in order:lines() do
            line = line:gsub("%s+$", "")
            if line ~= "" and not line:find("^#") then
                files[#files + 1] = "lua/" .. line
            end
        end
        order:close()
        local missing = {}
        for _, f in ipairs(files) do
            local h = io.open(f, "r")
            local txt = h and h:read("*a") or ""
            if h then
                h:close()
            end
            local is_bot = f:find("bot%.lua$") ~= nil
            for root, als in pairs(ALIAS) do
                for _, a in ipairs(als) do
                    local short = not a:find("%.") and a ~= root and root:find("^Bot%.")
                    if not (short and not is_bot) then
                        local pat = "[^%w_%.]" .. a:gsub("%.", "%%.") .. "%.([%l_][%w_]*)%s*=%s*([^=])"
                        for field, nxt in ("\n" .. txt):gmatch(pat) do
                            local t = SN.path_get(root)
                            local live = type(t) == "table" and rawget(t, field) or nil
                            local rules = SN.FIELD_RULES[root] or {}
                            local fn_rhs = nxt == "f"
                            if
                                not rules[field]
                                and type(live) ~= "function"
                                and not fn_rhs
                                and not SN.OWNED[root .. "." .. field]
                                and not (SN.CACHES[root] or {})[field]
                            then
                                missing[root .. "." .. field] = true
                            end
                        end
                    end
                end
            end
        end
        local out = {}
        for k in pairs(missing) do
            out[#out + 1] = k
        end
        table.sort(out)
        assert.are.equal(0, #out, "fields with no rule (classify them in SN.FIELD_RULES): " .. table.concat(out, ", "))
    end)

    it(
        "EB2 (REV4A A1/A2/A3). a NEW field (top-level Bot, inside a Bot module table, any other root) never ships",
        function()
            red_activation()
            Bot._zz_new = { card_name = SECRET_HAND }
            Bot._PP.zz_new = { card_name = SECRET_HAND, unit_id = "R" }
            Bot._M7.zz_new = SECRET_HAND
            Bot._M5.zz_new = { SECRET_HAND }
            Phases._zz_new = { card_name = SECRET_HAND }
            Bridge._zz_new = SECRET_HAND
            AgentView.zz_new = { SECRET_HAND }
            local t = SN.capture({ seat = "player2" })
            assert.is_nil(t:find(SECRET_HAND, 1, true), "ships at " .. where(t, SECRET_HAND))
            -- listed: the mirror traps a read of each (a counted refusal, never a silent nil)
            local g = SN.decode(t)
            local wh = {}
            for _, p in ipairs(SN.materialize(g)["~withheld"] or {}) do
                wh[p] = true
            end
            assert.is_true(
                wh["Bot._PP.zz_new"] and wh["Bot._M7.zz_new"] and wh["Bot._M5.zz_new"],
                "module fields listed"
            )
            local sk = {}
            for _, k in ipairs(g.skipped.Bridge or {}) do
                sk["Bridge." .. k] = true
            end
            for _, k in ipairs(g.skipped.Phases or {}) do
                sk["Phases." .. k] = true
            end
            assert.is_true(sk["Bridge._zz_new"] and sk["Phases._zz_new"], "root fields listed")
        end
    )

    it("EB3. in the mirror, a read of a withheld module field or an unruled root field is a counted trap", function()
        -- (shuffle) the traps are metatables on the LIVE module tables (the mirror's VM wants that; this one does
        -- not): a table left with one is skipped by the function index, and a later test shipped 58 unnamed
        -- functions. Every module table and Bot's own sub-tables get their metatable back.
        local saved = {}
        local function keep(t)
            if type(t) == "table" and saved[t] == nil then
                saved[t] = getmetatable(t) or false
            end
        end
        for g, t in pairs(_G) do
            if type(g) == "string" and type(t) == "table" and g ~= "_G" and g ~= "package" then
                keep(t)
            end
        end
        for _, t in pairs(Bot) do
            keep(t)
        end
        finally(function()
            for t, mt in pairs(saved) do
                setmetatable(t, mt or nil)
            end
        end)
        SN.install_traps({ skipped = { Bridge = { "_zz_new" } } }, { ["~withheld"] = { "Bot._M7.zz_new" } })
        SN.install_nested_traps({ ["~withheld"] = { "Bot._M7.zz_new" } })
        local h0 = SN.trap_hits
        local _ = Bridge._zz_new
        local _2 = Bot._M7.zz_new
        local hits = SN.trap_hits - h0
        SN.install_traps({ skipped = {} }, { ["~withheld"] = {} })
        SN.withheld_now = nil
        assert.are.equal(2, hits)
    end)
end)

-- =========================================================================
-- The link in mirror mode (helpers as spec/s178_r3_flow_spec.lua's)
-- =========================================================================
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

describe("R4 F-A -- no local build while the mirror is on: the built-in bot takes ONE decision", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("FA1. a refused snapshot: the bot answers that decision, the agent gets the next one", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rl0 = Bot._remote.rows_local or 0
        reply(last("/snapshot"), 200, { ok = false, fallback = true, why = "x" })
        assert.are.equal(rl0, Bot._remote.rows_local or 0, "no rows built here")
        assert.are.equal(0, #all("/decision"), "no body built here")
        local tell = last("/decided_by_bot")
        assert.is_table(tell, trail())
        assert.are.equal(st.id, tell.body.id)
        -- (round 5, REVIEW5A G-C: the bridge's free text "x" is never used; an unknown code is the generic sentence)
        assert.are.equal(AgentLink.BOT_REASON_OTHER, tell.body.reason)
        -- the bot's own tick answers it (the take-over's path), and the seat is still the agent's
        reply(tell, 200, { ok = true })
        local d0 = State.pending_decision
        local w = tick()
        assert.are_not.equal("remote", w)
        assert.is_true(State.is_remote("player2"), "the seat stays the agent's")
        assert.is_true(State.pending_decision ~= d0 or Bot._remote.once ~= nil)
        -- one chat line per game
        local n = 0
        for _, l in ipairs(said) do
            if l:find("built-in bot took one", 1, true) then
                n = n + 1
            end
        end
        assert.are.equal(1, n)
    end)

    it("FA2. the agent's answer to that decision gets one plain sentence; the next decision is the agent's", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/snapshot"), 200, { ok = false, fallback = true, why = "y" })
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, code = "1" })
        local told = nil
        for _, b in ipairs(delivered()) do
            told = b
        end
        assert.is_table(told)
        assert.is_false(told.ok)
        assert.are.equal(AgentLink.bot_sentence(AgentLink.BOT_REASON_OTHER), told.reason) -- (round 5, G-C)
        assert.are.equal(0, Bot._remote.answers, "never delivered")
        -- a new decision of the seat: the agent's again (handed to the sink)
        Bot._remote.once = nil
        State.pending_decision = nil
        Phases._prompt_action()
        local sends = Bot._remote.sends
        tick()
        assert.is_true(Bot._remote.sends > sends, "the next item goes to the agent")
    end)

    it("FA3 (REV4B R3, m-1). a 409 to the snapshot never builds the rows in TTS while the hello is out", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local rl0 = Bot._remote.rows_local or 0
        reply(last("/snapshot"), 409, { error = "not the connected game (say hello first)" })
        assert.is_table(last("/hello"), "fixture: a hello is out")
        tick(3)
        assert.are.equal(rl0, Bot._remote.rows_local or 0, "rows built in TTS (a freeze) before the hello returned")
        assert.are.equal(0, AgentLink.stats.bot_decided, "nor handed to the bot: the hello sends it again")
    end)

    it("FA4 (REV4B R5, m-2). a hello between reply slices is MOVED ON (nothing counted, nothing built here)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = the_rows()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        reply(last("/snapshot"), 200, rows_reply(st, rec, nil, '"AgentView.J.cursor.player2":' .. SN.graph_text(99)))
        -- frame 2 (the decode is frame 1) applies the write-back; then the hello. (round 5: the rows' install is the
        -- frame that shows the decision, so the hello comes before it: one queued frame, the write-back's)
        local ran = 0
        while #q > 0 and ran < 1 do
            table.remove(q, 1)()
            ran = ran + 1
        end
        hello_again()
        while #q > 0 do
            table.remove(q, 1)()
        end
        assert.are.equal(0, AgentLink.stats.bot_decided, "no decision handed to the bot")
        assert.are.equal(0, #all("/decision"), "nothing built here")
        assert.are_not.equal(99, AgentView.J.cursor.player2, "MOVED ON: its write-back taken back (E-D)")
        tick(2)
        while #q > 0 do
            table.remove(q, 1)()
        end
        assert.is_true(#all("/snapshot") >= 2, "the item is sent again through the mirror: " .. trail())
    end)

    it("FA5 (REV4B R1). after the bot took a decision and a hello, the next decision's answer runs", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        reply(last("/snapshot"), 200, { ok = false, fallback = true, why = "z" })
        reply(last("/decided_by_bot"), 200, { ok = true })
        hello_again()
        -- the engine raises the seat's next decision
        Bot._remote.once = nil
        State.pending_decision = nil
        Phases._prompt_action()
        tick()
        local s2 = last("/snapshot")
        assert.is_table(s2, trail())
        local st2 = Bot.remote_status()
        assert.are_not.equal(st.id, st2.id)
        local rec = the_rows()
        reply(s2, 200, rows_reply(st2, rec))
        reply(last("/poll"), 200, { kind = "answer", id = st2.id, gen = st2.gen, code = "1" })
        assert.are.equal(1, Bot._remote.answers, "answered, no livelock")
    end)

    it("FA6. mirror off (another stamp): the mod builds every decision itself, exactly as before the mirror", function()
        pair_mirror("ffffffffffffffff", true)
        assert.is_false(AgentLink.mirror)
        blue_menu()
        tick()
        assert.are.equal(0, #all("/snapshot"))
        local d = last("/decision")
        assert.is_table(d, trail())
        assert.is_nil(d.body.built_in_game, "no announce (deleted with the rebuild)")
        assert.is_nil(d.body.rebuilt)
        assert.is_number(d.body.serial, "F-B: every post names the serial")
    end)
end)

describe("R4 E-A -- recipe arguments by declared shape, identity never from outside", function()
    after_each(function()
        Bot._tried, Bot._cast_plan, Bot._skill_plan, Bot._cost_pick, Bot._tether_plan = nil, nil, nil, nil, nil
        Bot._m6_plan = nil
        State.pending_decision = nil
        State.current_activation = nil
    end)

    local function red_target_prompt()
        return {
            type = "action_select_spell_target",
            player_key = "player1",
            context = { card_name = SECRET_HAND, valid_targets = { { unit_id = "T" }, { unit_id = "R" } } },
        }
    end

    it("EA1 (REV4A X1). reaction_before's extra fields can never make the plan the opponent's", function()
        Bot._levels = { player1 = "normal" }
        red_activation()
        Bot.recipe("spell_before", "player1", { card_name = SECRET_HAND })()
        State.pending_decision = { type = "swift_reaction", player_key = "player2", context = {} }
        local fn = Bot.recipe_checked("reaction_before", {
            n = 3,
            "player2",
            "Healing Light",
            { pk = "player1", card_name = SECRET_HAND, point_plan = { unit_pick = "R" } },
        }, "player2")
        assert.is_nil(fn, "an extra key (pk, card_name) is refused by the declared shape")
        -- and the body itself never takes identity from its extras (the bot's own rows, in TTS)
        Bot._reaction_arm("player2", "Healing Light", { pk = "player1", card_name = "X" }, {})
        local p = Bot._cast_plan
        assert.is_true(p == nil or (p.pk == "player2" and p.card_name == "Healing Light"))
        State.pending_decision = nil
    end)

    it("EA2. every recipe declares its arguments; an unknown key or a wrong type refuses", function()
        for name in pairs(Bot.RECIPES) do
            assert.is_table(Bot.RECIPE_ARGS[name], "no declared arguments: " .. name)
        end
        blue_menu()
        local T = "T"
        local cases = {
            { "spell_before", { n = 2, "player2", { card_name = "Healing Light", zz = 1 } } },
            { "spell_before", { n = 2, "player2", { card_name = "Healing Light", point_plan = { pk = "player1" } } } },
            { "reaction_before", { n = 3, "player2", "Healing Light", { seeker_plan = { picks = {}, owner = "x" } } } },
            { "echo_before", { n = 4, "player2", "Healing Light", "Healing Light", { pk = "player1" } } },
            { "skill_before", { n = 3, T, { name = "Charge", pk = "player1" }, nil } },
            { "s2_arm", { n = 4, "spelleater", "k", { unit_id = "R" }, true } },
            { "s2_arm", { n = 4, "spelleater", "k", { act = {} }, true } },
            { "charge_before", { n = 2, T, 5 } },
            { "kb_button", { n = 2, 2.5, "push" } },
            { "carry", { n = 5, "player2", "g", "x", 0, 0 } },
            { "cost_pick", { n = 2, { "x" }, T } },
            { "die_roll", { n = 1, { "why" } } },
            { "av_equip", { n = 3, "Healing Light", T, "player1" } },
            { "placement_confirm", { n = 1, "x" } },
        }
        for _, c in ipairs(cases) do
            local fn, why = Bot.recipe_checked(c[1], c[2], "player2")
            assert.is_nil(fn, c[1] .. " accepted a value of another shape")
            assert.is_truthy(tostring(why):find("shape", 1, true) or tostring(why):find("more arguments", 1, true), why)
        end
    end)

    it("EA3. S2.arm's plan keeps its own identity (act, unit, kind) whatever its fields say", function()
        blue_menu()
        Bot._M6S2 = Bot._M6S2
        local f = Bot.RECIPES.s2_arm
        f({ n = 4, "spelleater", "k1", { spell_name = "Healing Light", unit_id = "R", kind = "zz" }, false })
        local p = Bot._m6_plan
        assert.are.equal("T", p.unit_id)
        assert.are.equal("spelleater", p.kind)
        assert.are.equal(State.current_activation, p.act)
    end)

    it("EA4 (REV4A survivors). each semantic check holds by itself", function()
        -- tether_plan: own activation only
        red_activation()
        assert.is_nil((Bot.recipe_checked("tether_plan", { n = 3, "T", "Healing Light", "Soul Tethering" }, "player2")))
        -- cost_pick: never inside the other seat's activation
        assert.is_nil((Bot.recipe_checked("cost_pick", { n = 2, "Fang", "T" }, "player2")))
        -- point_before: the seat's own plan only
        Bot._cast_plan = { pk = "player1", card_name = "Healing Light" }
        assert.is_nil((Bot.recipe_checked("point_before", { n = 4, "player2", "x", "k", "spell" }, "player2")))
        -- equip_select: the seat's own (never the other seat's card object)
        assert.is_nil((Bot.recipe_checked("equip_select", { n = 3, "player1", "Healing Light", nil }, "player2")))
        assert.is_nil((Bot.recipe_checked("equip_target", { n = 3, "player2", "Healing Light", "R" }, "player2")))
    end)
end)

describe("R4 E-C -- a named card ships only while it is public", function()
    after_each(function()
        AgentView._named_cast = {}
        Bridge._pending_spell_drop = nil
        Bot._cast_plan = nil
        State.pending_decision = nil
        State.decision_queue = {}
    end)

    it("EC1 (REV4A A4). a stale capture of Red's spell drop does not ship", function()
        red_activation()
        Bridge._pending_spell_drop = { guid = "abc123", player_key = "player1", card_name = SECRET_HAND }
        blue_after_red()
        local t = SN.capture({ seat = "player2" })
        assert.is_nil(t:find(SECRET_HAND, 1, true), "ships at " .. where(t, SECRET_HAND))
    end)

    it("EC2 (REV4A N1). Red's menu 'cast <hand card>' then cancelled: the name never ships", function()
        AgentView.install("player2")
        red_activation()
        local d = State.pending_decision
        if not (d and d.type == "action_choose_action") then
            Phases._prompt_action()
            d = State.pending_decision
        end
        AgentView.on_decision(d, { action = "spell", card_name = SECRET_HAND })
        blue_after_red()
        local t = SN.capture({ seat = "player2" })
        assert.is_nil(t:find(SECRET_HAND, 1, true), "ships at " .. where(t, SECRET_HAND))
        -- while that cast is under way in the open (a prompt of it in front), it ships: the view reads it alike
        -- (S178 round 7, REVIEW7A L-G) amended: "State.decision_queue" is no engine field (the queue is
        -- State._decision_queue, which never ships); the cast's prompt is put IN FRONT, the case the rule reads
        State.pending_decision = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = { card_name = SECRET_HAND },
        }
        local t2 = SN.capture({ seat = "player2" })
        assert.is_truthy(t2:find(SECRET_HAND, 1, true))
    end)

    it("EC3 (REV4B R7, F-G). TTS: caster_of names the caster with a second copy of the spell in hand", function()
        State.players.player1.hand = { SECRET_HAND }
        ResolutionStack._stack = {}
        Bot._cast_plan = { pk = "player1", card_name = SECRET_HAND }
        assert.are.equal("player1", Bot._M5.caster_of(SECRET_HAND))
    end)

    it("EC4 (F-G). with no plan and no frame caster_of is nil, as before; a frame names its caster", function()
        Bot._cast_plan = nil
        ResolutionStack._stack = {}
        assert.is_nil(Bot._M5.caster_of(SECRET_HAND))
        ResolutionStack._stack = { { source_id = SECRET_HAND, context = { player_key = "player2" } } }
        assert.are.equal("player2", Bot._M5.caster_of(SECRET_HAND))
        ResolutionStack._stack = {}
    end)

    it("EC5. the other seat's open walk ships no card", function()
        AgentView.install("player2")
        AgentView.J.walk.player1 = { card = SECRET_HAND, lines = { "a" }, id = 3 }
        local t = SN.capture({ seat = "player2" })
        AgentView.J.walk.player1 = nil
        assert.is_nil(t:find(SECRET_HAND, 1, true), "ships at " .. where(t, SECRET_HAND))
    end)
end)

describe("R4 E-D -- every exit after the write-back takes back only the keys it wrote", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it(
        "ED1 (REV4A S1, fixture corrected: mastery_hist is the mirror's own now). MOVED ON between frames: undone",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local snaps = open("/snapshot")
            assert.is_true(#snaps > 0)
            local q = {}
            stub(AgentLink, "_next_frame", function(fn)
                q[#q + 1] = fn
            end)
            local c0 = AgentView.J.cursor.player2
            local rows = '{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["o"],[{"r":3}]],[["label","call"],["x","nope"]]]}'
            local text = '{"ok":true,"id":'
                .. st.id
                .. ',"serial":'
                .. AgentLink.mirror_serial
                .. ',"writeback":{"v":4,"seq":1,"w":{"AgentView.J.cursor.player2":{"root":77,"tabs":[]}},"rows":'
                .. rows
                .. "}}"
            reply(snaps[#snaps], 200, text)
            -- (the decode ran in the reply's own call: a small text is one step) frame 2: the write-back
            table.remove(q, 1)()
            assert.are.equal(77, AgentView.J.cursor.player2, "fixture: applied in frame 2")
            AgentLink.mirror_serial = AgentLink.mirror_serial + 1
            while #q > 0 do
                table.remove(q, 1)()
            end
            assert.are.equal(c0, AgentView.J.cursor.player2, "taken back")
        end
    )

    it("ED2. the undo restores the keys the write-back wrote, never what TTS added meanwhile", function()
        blue_menu()
        local saved = AgentView.private
        -- (amended, S178 round 8, VERIFY8 F1 / M-A: the private path is "take": the told line "1" is removed, the
        -- undo puts it back at its place; the line TTS added meanwhile stays)
        AgentView.private = { player1 = {}, player2 = { "1" } }
        local ok, _, _, _, commit = SN.apply_writeback(
            '{"v":4,"seq":1,"w":{"AgentView.private.player2":' .. SN.graph_text({ "1" }) .. "}}",
            "player2",
            { prepare = true }
        )
        assert.is_true(ok)
        local undo = commit()
        assert.are.same({}, AgentView.private.player2)
        table.insert(AgentView.private.player2, "TTS added this")
        undo()
        assert.are.same({ "1", "TTS added this" }, AgentView.private.player2)
        AgentView.private = saved
    end)
end)

describe("R4 E-E -- deck searches in a canonical order", function()
    it("EE1. the matches reach the seat sorted by name, in the view and in the snapshot", function()
        blue_menu()
        State.pending_decision = {
            type = "echo_of_sarstan",
            player_key = "player2",
            context = { matches = { "Zealous Smite", "Arcane Bolt", "Healing Light", "Arcane Bolt" } },
        }
        Bot._remote.cur = {
            id = 9,
            pk = "player2",
            item = { pk = "player2", decision = State.pending_decision },
            decision = State.pending_decision,
        }
        local rows = AgentView.rows(Bot._remote.cur.item, "local")
        local names = {}
        for _, r in ipairs(rows) do
            local v = type(r.value) == "table" and r.value.card_name or nil
            if v and not r.i then
                names[#names + 1] = v
            end
        end
        -- (the view lists one option per card: the copies of a name are one answer)
        local tail = {}
        for i = #names - 2, #names do
            tail[#tail + 1] = names[i]
        end
        assert.are.same({ "Arcane Bolt", "Healing Light", "Zealous Smite" }, tail)
        local g = SN.decode(SN.capture({ seat = "player2" }))
        local vals = SN.materialize(g)
        assert.are.same(
            { "Arcane Bolt", "Arcane Bolt", "Healing Light", "Zealous Smite" },
            vals["State.pending_decision"].context.matches
        )
        State.pending_decision = nil
    end)
end)

describe("R4 F-C -- every TTS-side step under the frame budget", function()
    it("FC1. the resumable decode reads what AL.decode reads, in steps of a bounded size", function()
        local texts = {
            '{"a":[1,2,{"b":"x\\ny","c":[true,false,null]}],"d":-1.5e3,"e":"\\u00e9","f":{}}',
            "[]",
            "[1,[2,[3,[4]]]]",
            '"just a string"',
            "5",
            '{"a":1,}',
            '{"a":1',
            "[1 2]",
            "nul",
        }
        local big = {}
        for i = 1, 3000 do
            big[i] = '{"k' .. i .. '":[' .. i .. ',"v"]}'
        end
        texts[#texts + 1] = "[" .. table.concat(big, ",") .. "]"
        for _, t in ipairs(texts) do
            local want = AgentLink.decode(t)
            local dec = AgentLink.decode_async(t, 50)
            local steps, done, got = 0, false, nil
            repeat
                done, got = dec.step()
                steps = steps + 1
            until done or steps > 100000
            assert.are.same(want, got, t:sub(1, 40))
            if #t > 10000 then
                assert.is_true(steps > 10, "the big text took more than one step: " .. steps)
            end
        end
    end)

    it("FC2. the function index is built a slice a step, a capture finishes it before it freezes", function()
        SN.reset_fn_index()
        local steps = 0
        while not SN.prepare_step(50) do
            steps = steps + 1
        end
        assert.is_true(steps > 3, "sliced: " .. steps)
        SN.reset_fn_index()
        local stepsn, text = 0, nil
        local q = {}
        SN.capture_async({ seat = "player2" }, function(fn)
            q[#q + 1] = fn
        end, function(t)
            text = t
        end)
        while #q > 0 do
            table.remove(q, 1)()
            stepsn = stepsn + 1
        end
        assert.is_string(text)
        assert.is_true(stepsn > 3)
    end)
end)

describe("R4 more cover (each guard by itself)", function()
    local real_code
    before_each(function()
        real_code = SN.CODE
        SN.CODE = STAMP
    end)
    after_each(function()
        SN.CODE = real_code
    end)

    it("FF4. the mirror names a function only from its boot index, never from a table a load wrote", function()
        SN._boot_fn = nil
        local stray = function() end
        AgentView.zz_hook = { fn = stray }
        -- a name that resolves in this state's tables but is no function of the boot index: a stub
        local g = { roots = { ["X.y"] = { f = "AgentView.zz_hook.fn" } }, tabs = {} }
        SN._boot_fn = {}
        local vals, missing, counts = SN.materialize(g)
        AgentView.zz_hook = nil
        SN._boot_fn = nil
        assert.are_not.equal(stray, vals["X.y"])
        assert.are.equal(1, counts.stubs)
        assert.is_true(missing["AgentView.zz_hook.fn"])
    end)

    it("FE3. a mirror whose own counter is far behind TTS's still runs a later registration after TTS's", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        Events.on_recipe("on_compute_stat", "stat_add", { "T", "acc", 1 }, { source_id = "zz_x", priority = 3 })
        local order = SN.handler_order()
        for _, r in ipairs(order.on_compute_stat) do
            r.q = r.q + 1e6 -- TTS's numbers are far above this runtime's
        end
        SN.apply_handler_order(order)
        Events.on_recipe("on_compute_stat", "stat_add", { "T", "acc", 2 }, { source_id = "zz_late", priority = 3 })
        local l = Events._sorted_handlers("on_compute_stat")
        assert.are.equal("zz_late", l[#l].source_id)
        Events.off("zz_x")
        Events.off("zz_late")
    end)

    it("FC3. a long rows list is installed over frames (AL.ROWS_PER_FRAME a frame)", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local rec = {}
        for i = 1, 90 do
            rec[i] = { o = { label = "x" .. i, send = "end" } }
        end
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        -- the rows rebuilt per frame: never more than AL.ROWS_PER_FRAME in one
        local per, most = 0, 0
        local real = AgentView.row_from_data
        stub(AgentView, "row_from_data", function(...)
            per = per + 1
            most = math.max(most, per)
            return real(...)
        end)
        reply(last("/snapshot"), 200, rows_reply(st, rec))
        local frames = 0
        while #q > 0 do
            per = 0
            table.remove(q, 1)()
            frames = frames + 1
        end
        assert.is_table(Bot._remote.cur.options, "installed")
        assert.are.equal(90, #Bot._remote.cur.options)
        assert.is_true(most <= AgentLink.ROWS_PER_FRAME, "rows in one frame: " .. most)
        assert.is_true(frames >= 5, "frames " .. frames)
    end)

    it(
        "FA7 (REV4B M-5). the snapshot post's hard bound is a bound: a dead build is the bot's within minutes",
        function()
            assert.is_true(AgentLink.SNAPSHOT_STALL_PUMPS >= AgentLink.BUILD_GRACE_S, "longer than the build's grace")
            assert.is_true(AgentLink.SNAPSHOT_STALL_PUMPS <= 240, "a bridge that never answers frees the seat")
            assert.is_true(AgentLink.MIRROR_STALL_PUMPS <= 30)
        end
    )

    it("FA8. a tick in the frame between the capture's end and its post never hands the decision to the bot", function()
        pair_mirror(STAMP, true)
        blue_menu()
        local q = {}
        stub(AgentLink, "_next_frame", function(fn)
            q[#q + 1] = fn
        end)
        tick()
        local guard = 0
        while AgentLink.mirror_pending ~= nil and #q > 0 and guard < 10000 do
            table.remove(q, 1)()
            guard = guard + 1
        end
        assert.is_nil(AgentLink.mirror_pending, "fixture: the capture is done")
        assert.are.equal(0, #all("/snapshot"), "fixture: its post waits for its frame")
        tick(2)
        assert.are.equal(0, AgentLink.stats.bot_decided, "handed to the bot while its post was due")
        while #q > 0 do
            table.remove(q, 1)()
        end
        assert.is_table(last("/snapshot"), trail())
    end)

    it("FB1. every hello names a rising serial, above every capture's before it", function()
        pair_mirror(STAMP, true)
        local h1 = last("/hello") or all("/hello")[#all("/hello")]
        local s1 = h1.body.serial
        assert.is_number(s1)
        blue_menu()
        tick()
        local cap = AgentLink.mirror_serial
        hello_again()
        local hs = all("/hello")
        local s2 = hs[#hs].body.serial
        assert.is_true(s2 > cap and cap > s1, s1 .. " " .. cap .. " " .. s2)
    end)
end)

describe("R4 order independence (found by the LuaJIT mirror)", function()
    it("OI1. a skill's text at an unknown level is the lowest level's, whatever the table's order", function()
        for _, levels in ipairs({ { [3] = "three", [4] = "four" }, { [4] = "four", [3] = "three" } }) do
            assert.are.equal("three", AgentView.lowest_level_text(levels))
        end
        SKILL_DB.zz_skill = { levels = { [4] = "four", [3] = "three" } }
        assert.are.equal("three", AgentView.skill_text("zz_skill", nil))
        SKILL_DB.zz_skill = nil
    end)
end)
