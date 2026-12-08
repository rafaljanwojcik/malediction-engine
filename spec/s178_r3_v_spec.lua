-- luacheck: ignore 211/all 211/trail 211/count 211/sliced 211/recipes_now 211/pair_from_menu
-- S178 round 3: the round-2 reviewers' repros (scratchpad v2a V1-V9), asserting the safe outcome, on the round-3
-- design (the mirror is untrusted: rows and write-backs are data). Set-up copied from spec/s178_mirror_spec.lua.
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

describe("S178 AM -- AgentLink's mirror mode", function()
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
        local h = last("/hello")
        assert.are.equal(STAMP, h.body.stamp, "the hello names the mod's stamp")
        reply(h, 200, { ok = true, agent = "connected", resumed = false, mirror = { stamp = stamp } })
        if not rows_too then
            -- the AM specs: the body from the bridge, the rows built here (phase I); the AP specs: the rows too
            AgentView.rows_defer = nil
        end
        Bot.stop()
        State.set_bot_driving(true)
    end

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
    -- ===================== round 2 reviewer v2a repros, round 3 (each asserts the SAFE outcome) ==================
    ---The bridge's reply with a raw rows graph text (what a hostile mirror can send: any JSON at all).
    local function raw_rows_reply(st, rows_text, w)
        return '{"ok":true,"id":'
            .. st.id
            .. ',"serial":'
            .. AgentLink.mirror_serial
            .. ',"writeback":{"v":4,"seq":1,"w":{'
            .. (w or "")
            .. '},"rows":'
            .. rows_text
            .. "}}"
    end
    ---One row { o = { label = ... }, ... } as a raw graph text: `o_extra` / `a_text` are raw JSON entries.
    local function one_row(o_keys, o_vals, a_keys, a_vals)
        local t = '{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["o"'
            .. (a_keys and ',"a"' or "")
            .. '],[{"r":3}'
            .. (a_keys and ',{"r":4}' or "")
            .. "]],[["
            .. o_keys
            .. "],["
            .. o_vals
            .. "]]"
        if a_keys then
            t = t .. ",[[" .. a_keys .. "],[" .. a_vals .. "]]"
        end
        return t .. "]}"
    end

    it("V1. a row's `call` naming a module function is no form a row has: refused, nothing of it runs", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local cur = Bot._remote.cur
        local st = Bot.remote_status()
        local hits = 0
        Endgame.v2a_probe = function()
            hits = hits + 1
        end
        reply(
            last("/snapshot"),
            200,
            raw_rows_reply(st, one_row('"label","call"', '"harmless looking",{"f":"Endgame.v2a_probe"}'))
        )
        -- (round 4, F-A) refused: the built-in bot takes the decision (never built here)
        assert.is_nil(cur.options, "no row of the mirror's was installed")
        assert.are.equal(1, AgentLink.stats.bot_decided)
        assert.are.equal(0, Bot._remote.rows_local or 0)
        Bot.remote_answer(st.id, st.gen, { code = "1" })
        for _ = 1, 5 do
            tick()
        end
        Endgame.v2a_probe = nil
        assert.are.equal(0, hits, "a module function named by the mirror ran in TTS")
    end)

    it("V1b. ... State.init as a row's call, or an equip's recipe as `call`: refused, the game stands", function()
        for _, call in ipairs({
            '{"f":"State.init"}',
            '{"rcp":"av_equip","args":{"r":4}}',
        }) do
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local rows = '{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["o"],[{"r":3}]],[["label","call"],["x",'
                .. call
                .. ']],[["n",1,2,3],[3,"Healing Light","T","player2"]]]}'
            reply(last("/snapshot"), 200, raw_rows_reply(st, rows))
            Bot.remote_answer(st.id, st.gen, { code = "1" })
            for _ = 1, 5 do
                tick()
            end
            assert.is_table(State.units.T, "the live game was reset by a mirror-made row (State.init)")
            assert.is_truthy(
                tostring(AgentLink.last_rows_refusal):find("call", 1, true)
                    or tostring(AgentLink.last_wb_refusal):find("shape", 1, true),
                tostring(AgentLink.last_rows_refusal) .. " / " .. tostring(AgentLink.last_wb_refusal)
            )
            State.pending_decision = nil
            State.current_activation = nil
            web.reqs = {}
            AgentLink.disarm()
        end
    end)

    it("V2. a bot answer whose deliver names a module function, or a recipe not in the registry: refused", function()
        for _, deliver in ipairs({
            '{"f":"Endgame.v2a_probe2"}',
            '{"rcp":"no_such_recipe","args":{"r":5}}',
            '{"rcp":"spell_before","args":{"r":5}}',
        }) do
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local st = Bot.remote_status()
            local hits = 0
            Endgame.v2a_probe2 = function()
                hits = hits + 1
            end
            local rows = '{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["o","a"],[{"r":3},{"r":4}]],'
                .. '[["label","i"],["y",1]],'
                .. '[["label","value","deliver"],["y","end",'
                .. deliver
                .. ']],[["n",1,2],[2,"player1",{"r":6}]],[["card_name"],["Healing Light"]]]}'
            reply(last("/snapshot"), 200, raw_rows_reply(st, rows))
            Bot.remote_answer(st.id, st.gen, { code = "1" })
            for _ = 1, 5 do
                tick()
            end
            Endgame.v2a_probe2 = nil
            assert.are.equal(0, hits, "a module function named as a bot answer's deliver ran in TTS")
            assert.are.equal(1, AgentLink.stats.bot_decided, "the bot took it (round 4, F-A): " .. deliver)
            assert.are.equal(0, Bot._remote.rows_local or 0, "never built here")
            State.pending_decision = nil
            State.current_activation = nil
            web.reqs = {}
            AgentLink.disarm()
        end
    end)

    it("V3. a recipe for the OTHER seat (zone_deliver with pk = player1) is refused", function()
        pair_mirror(STAMP, true)
        blue_menu()
        tick()
        local st = Bot.remote_status()
        local seen = nil
        local real = Bot.seat_color
        Bot.seat_color = function(pk)
            seen = pk
            return real(pk)
        end
        local rows = '{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["o","a"],[{"r":3},{"r":4}]],[["label","i"],["z",1]],'
            .. '[["label","value","deliver"],["z","end",{"rcp":"zone_deliver","args":{"r":5}}]],'
            .. '[["n",1,2],[2,"nowhere","player1"]]]}'
        reply(last("/snapshot"), 200, raw_rows_reply(st, rows))
        Bot.remote_answer(st.id, st.gen, { code = "1" })
        for _ = 1, 5 do
            tick()
        end
        Bot.seat_color = real
        assert.is_nil(seen, "a delivery for player1 ran from player2's mirror-made row")
        -- (round 4, E-A: the declared argument shapes refuse it first: the seat argument is not the seat)
        local why = tostring(AgentLink.last_rows_refusal)
        -- (round 6, REVIEW6A I-A / I-B, amended: the zone "nowhere" is no corner index now, refused as argument 1,
        -- and a recipe at a decision type it is never made for is refused before its arguments)
        assert.is_truthy(
            why:find("another seat", 1, true)
                or why:find("argument 2 is not of its shape", 1, true)
                or why:find("argument 1 is not of its shape", 1, true)
                or why:find("not made at", 1, true),
            why
        )
    end)

    it("V4. no write-back form names a captured live table: the round-2 alias chain changes nothing", function()
        blue_menu()
        local u = State.units.T
        local h0 = u.health
        for _, w in ipairs({
            '{"v":4,"seq":1,"w":{"AgentView.private.player2":{"root":{"s":5},"tabs":[]}}}',
            '{"v":4,"seq":1,"w":{"AgentView.private.player2":{"root":{"a":"upos","k":"T"},"tabs":[]}}}',
            '{"v":4,"seq":1,"w":{"AgentView.private.player2":{"root":{"a":"units"},"tabs":[]}}}',
            '{"v":4,"seq":1,"w":{"AgentView.private.player2":{"root":{"r":1},"tabs":'
                .. '[[["health","owner"],[0,"player2"]]]}}}',
        }) do
            SN.apply_writeback(w, "player2", {})
            assert.are.equal(h0, u.health, "State.units.T.health written through " .. w)
            assert.are.equal("player2", u.owner)
        end
        -- (the last one is a legal merge of the seat's private looks: it wrote AgentView.private, never the unit)
        AgentView.private.player2 = {}
    end)

    it(
        "V5. AgentView.cur cannot be pointed at a live State table: TTS's own view code never writes the game",
        function()
            pair_mirror(STAMP, true)
            blue_menu()
            tick()
            local cur = Bot._remote.cur
            local u = State.units.T
            local kept_cur = AgentView.cur
            for _, w in ipairs({
                '{"v":4,"seq":1,"w":{"AgentView.cur":{"root":{"a":"units"},"tabs":[]}}}',
                '{"v":4,"seq":1,"w":{"AgentView.cur":{"fields":{"item":{"root":{"a":"units"},"tabs":[]}}}}}',
                '{"v":4,"seq":1,"w":{"AgentView.cur":{"fields":{"full":{"root":{"a":"upos","k":"T"},"tabs":[]}}}}}',
            }) do
                assert.is_false((SN.apply_writeback(w, "player2", { item = cur.item })), w)
            end
            assert.are.equal(kept_cur, AgentView.cur)
            pcall(AgentView.rows, cur.item, "local")
            local polluted = rawget(u, "full") ~= nil or rawget(u, "full_item") ~= nil
            assert.is_false(polluted, "AV.rows wrote full/full_item into State.units.T")
        end
    )

    it("V6. type confusion: AgentView.cur = 5 (or its id a string, or it cleared) is refused", function()
        blue_menu()
        local kept_cur = AgentView.cur
        for _, w in ipairs({
            '{"v":4,"seq":1,"w":{"AgentView.cur":{"root":5,"tabs":[]}}}',
            '{"v":4,"seq":1,"w":{"AgentView.cur":{"fields":{"id":{"root":"x","tabs":[]}}}}}',
            '{"v":4,"seq":1,"w":{"AgentView.cur":{"fields":{"id":{"root":{"z":1},"tabs":[]}}}}}',
            '{"v":4,"seq":1,"w":{"AgentView.J.cursor.player2":{"root":{"z":1},"tabs":[]}}}',
        }) do
            local ok = SN.apply_writeback(w, "player2", {})
            assert.is_false(ok, w)
        end
        assert.are.equal(kept_cur, AgentView.cur)
        assert.is_number(AgentView.cur.id)
    end)

    it("V7. Bot._tried / Bot._PP.goal_lock: of the right shape, own units only, own activation only", function()
        blue_menu()
        -- a string for the tried set, or a goal lock for a unit that is not a unit of the seat: refused
        for _, w in ipairs({
            '{"v":4,"seq":1,"w":{"Bot._tried":{"root":"x","tabs":[]}}}',
            '{"v":4,"seq":1,"w":{"Bot._PP.goal_lock":{"root":{"r":1},"tabs":[[["E9"],[{"r":2}]],[[],[]]]}}}',
            '{"v":4,"seq":1,"w":{"Bot._PP.goal_lock":{"root":{"r":1},"tabs":[[["R"],[{"r":2}]],[[],[]]]}}}',
        }) do
            assert.is_false((SN.apply_writeback(w, "player2", {})), w)
        end
        assert.is_not.equal("x", Bot._tried)
        -- (round 4, F-D) the goal locks are the mirror's own memory: no write-back reaches them at all
        Bot._PP.goal_lock.R = { sig = "theirs" }
        assert.is_false(
            (
                SN.apply_writeback(
                    '{"v":4,"seq":1,"w":{"Bot._PP.goal_lock":{"root":{"r":1},"tabs":'
                        .. '[[["T"],[{"r":2}]],[["sig"],["mine"]]]}}}',
                    "player2",
                    {}
                )
            )
        )
        assert.are.equal("theirs", Bot._PP.goal_lock.R.sig)
        assert.is_nil(Bot._PP.goal_lock.T)
        -- the opponent's activation: its tried set is never written
        State.current_activation = { unit_id = "R", ap = 2 }
        assert.is_false(
            (
                SN.apply_writeback(
                    '{"v":4,"seq":1,"w":{"Bot._tried":{"root":{"r":1},"tabs":[[["unit_id"],["R"]]]}}}',
                    "player2",
                    {}
                )
            )
        )
        Bot._PP.goal_lock.R, Bot._PP.goal_lock.T = nil, nil
        Bot._tried = nil
    end)

    it("V8. a merge write keyed by a live State table (an anchor as a key) is refused", function()
        blue_menu()
        -- (round 4, F-D: husk_seen is the mirror's own; the merge path left is AgentView.private.<seat>)
        AgentView.private = { player1 = {}, player2 = {} }
        local ok = SN.apply_writeback(
            '{"v":4,"seq":1,"w":{"AgentView.private.player2":{"root":{"r":1},"tabs":[[{"a":"units"}],[{"r":2}]],'
                .. "[[],[]]]}}}",
            "player2",
            {}
        )
        assert.is_false(ok)
        for k in pairs(AgentView.private.player2) do
            assert.is_not.equal(State.units, k)
        end
    end)

    it("V8b. a seq applies once and in order: the same or an older one is refused", function()
        blue_menu()
        local w = function(seq, n)
            return '{"v":4,"seq":' .. seq .. ',"w":{"AgentView.J.cursor.player2":{"root":' .. n .. ',"tabs":[]}}}'
        end
        local ok, _, _, seq = SN.apply_writeback(w(3, 30), "player2", { seq = 0 })
        assert.is_true(ok)
        assert.are.equal(3, seq)
        assert.is_false((SN.apply_writeback(w(3, 31), "player2", { seq = 3 })))
        assert.is_false((SN.apply_writeback(w(2, 32), "player2", { seq = 3 })))
        assert.are.equal(30, AgentView.J.cursor.player2)
        assert.is_true((SN.apply_writeback(w(5, 35), "player2", { seq = 3 })))
        assert.are.equal(35, AgentView.J.cursor.player2)
        assert.is_false((SN.apply_writeback('{"v":4,"w":{}}', "player2", {})), "no seq")
    end)

    it(
        "V9. a mirror row with an illegal value (attack out of range, a spell not in hand) is refused by the engine",
        function()
            for _, v in ipairs({
                { action = "attack", target_id = "R" },
                { action = "spell", card_name = "Fireball" },
                { action = "attack", target_id = "T" },
            }) do
                pair_mirror(STAMP, true)
                blue_menu()
                tick()
                local st = Bot.remote_status()
                local rec = { { o = { label = "illegal", send = v } } }
                reply(last("/snapshot"), 200, rows_reply(st, rec))
                Bot.remote_answer(st.id, st.gen, { code = "1" })
                for _ = 1, 5 do
                    tick()
                end
                local d1 = State.pending_decision
                assert.are.equal("action_choose_action", d1 and d1.type, "the menu again")
                assert.are.equal(2, State.current_activation and State.current_activation.ap, "no AP spent")
                assert.are.equal(12, State.units.R.health)
                assert.are.equal(12, State.units.T.health)
                State.pending_decision = nil
                State.current_activation = nil
                web.reqs = {}
                AgentLink.disarm()
            end
        end
    )
end)

-- =========================================================================
-- Round 3 (design 1): the hostile fuzz -- random well-formed write-backs against every writable path
-- =========================================================================
describe("S178 round 3 FZ -- hostile write-backs", function()
    ---A deep copy of plain data (functions by identity), for before/after comparisons.
    local function snap(v, seen)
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
            c[snap(k, seen)] = snap(x, seen)
        end
        return c
    end

    local seed = 1
    local function rnd(n)
        seed = (seed * 1103515245 + 12345) % 2147483648
        return (seed % n) + 1
    end

    local ANCH = {
        '{"a":"units"}',
        '{"a":"act"}',
        '{"a":"item"}',
        '{"a":"upos","k":"T"}',
        '{"a":"upos","k":"R"}',
        '{"a":"hpos","k":"husk_1"}',
        '{"a":"stg","k":1}',
        '{"a":"nope"}',
    }
    local KEYS = { '"T"', '"R"', '"label"', '"id"', '"x"', "1", "2", '"names"', '"game"', '"act"', '"sig"' }

    ---A random graph text: scalars, tables (random keys and values), anchors, markers, functions and refs.
    local function rgraph()
        local tabs = {}
        local function val(depth)
            local r = rnd(12)
            if r == 1 then
                return '"s' .. rnd(99) .. '"'
            elseif r == 2 then
                return tostring(rnd(1000) - 500)
            elseif r == 3 then
                return rnd(2) == 1 and "true" or "false"
            elseif r == 4 then
                return ANCH[rnd(#ANCH)]
            elseif r == 5 then
                return '{"z":1}'
            elseif r == 6 then
                return '{"f":"State.init"}'
            elseif r == 7 then
                return '{"s":' .. rnd(40) .. "}"
            elseif r == 8 then
                return '{"rcp":"zone_deliver","args":{"r":1}}'
            elseif depth > 3 then
                return '"leaf"'
            end
            local id = #tabs + 1
            tabs[id] = false
            local ks, vs = {}, {}
            for i = 1, rnd(4) - 1 do
                ks[i] = (rnd(5) == 1) and ANCH[rnd(#ANCH)] or KEYS[rnd(#KEYS)]
                vs[i] = val(depth + 1)
            end
            tabs[id] = "[[" .. table.concat(ks, ",") .. "],[" .. table.concat(vs, ",") .. "]]"
            return '{"r":' .. id .. "}"
        end
        local root = val(0)
        return '{"root":' .. root .. ',"tabs":[' .. table.concat(tabs, ",") .. "]}"
    end

    it(
        "FZ1. random write-backs change nothing outside the writable paths, alias no live table, break no build",
        function()
            pair_from_menu()
            AgentLink.mirror = false
            blue_menu()
            tick()
            local item = Bot._remote.cur and Bot._remote.cur.item
            local state0 = snap(State.serialize())
            local units0 = State.units
            local paths = SN.writable("player2")
            local accepted, tries = 0, 0
            local seq = 0
            for round = 1, 120 do
                for _, w in ipairs(paths) do
                    tries = tries + 1
                    local body
                    if w.mode == "fields" then
                        local fs = {}
                        local names = {}
                        for f in pairs(w.sh.shape.f) do
                            names[#names + 1] = f
                        end
                        table.sort(names)
                        for i = 1, rnd(3) do
                            fs[i] = '"' .. names[rnd(#names)] .. '":' .. rgraph()
                        end
                        body = '{"fields":{' .. table.concat(fs, ",") .. "}}"
                    else
                        body = rgraph()
                    end
                    seq = seq + 1
                    local text = '{"v":4,"seq":' .. seq .. ',"w":{"' .. w.path .. '":' .. body .. "}}"
                    local ok = SN.apply_writeback(text, "player2", { item = item, seq = seq - 1 })
                    if ok then
                        accepted = accepted + 1
                    end
                end
                -- the game itself is untouched, and a later local build still works
                assert.are.same(state0, snap(State.serialize()), "round " .. round)
                assert.are.equal(units0, State.units)
                local c = Bot._remote.cur
                local okr, rows = pcall(AgentView.rows, c.item, "local")
                assert.is_true(okr, "round " .. round .. ": " .. tostring(rows))
                local okp, body = pcall(AgentView.payload, Bot._RM.packet(c))
                assert.is_true(okp, "round " .. round .. ": " .. tostring(body))
                assert.are.same(state0, snap(State.serialize()), "round " .. round .. " after the builds")
            end
            assert.is_true(accepted > 0, "some random values fit their shapes (else the fuzz proves nothing)")
            assert.is_true(accepted < tries)
            -- no writable value holds a live table of the game but the anchors its shape names
            local live = {}
            local function mark(t, depth)
                if type(t) ~= "table" or live[t] or depth > 6 then
                    return
                end
                live[t] = true
                for k, x in pairs(t) do
                    mark(k, depth + 1)
                    mark(x, depth + 1)
                end
            end
            mark(State.units, 0)
            mark(State.pending_decision, 0)
            mark(State.players, 0)
            local allowed = { [State.units] = true, [State.current_activation or {}] = true, [item or {}] = true }
            for _, u in pairs(State.units) do
                allowed[u.position or {}] = true
            end
            local function scan(v, where, seen)
                if type(v) ~= "table" or seen[v] then
                    return
                end
                seen[v] = true
                if live[v] and not allowed[v] then
                    error("a writable value aliases a live table at " .. where)
                end
                if allowed[v] then
                    return
                end
                for k, x in pairs(v) do
                    scan(x, where .. "." .. tostring(k), seen)
                end
            end
            for _, w in ipairs(paths) do
                local p = SN.path_get(table.concat(w.parent, "."))
                scan(type(p) == "table" and p[w.key] or nil, w.path, {})
            end
            -- a later local build still works (its rows and its body)
            local cur = Bot._remote.cur
            local okr, rows = pcall(AgentView.rows, cur.item, "local")
            assert.is_true(okr, tostring(rows))
            local okp, body = pcall(AgentView.payload, Bot._RM.packet(cur))
            assert.is_true(okp, tostring(body))
        end
    )

    it("FZ2. the mirror side: a query cut short is taken back whole (SN.wb_checkpoint / SN.wb_rollback)", function()
        blue_menu()
        AgentView.cur = { id = 1, staged_idx = 1 }
        local g = SN.decode(SN.capture({ seat = "player2" }))
        SN._last = { g = g, built = {}, vals = {} }
        SN.wb_begin()
        local cp = SN.wb_checkpoint()
        -- (round 4, F-H) and the mirror's own memories (F-D)
        local ocp = SN.owned_checkpoint("player2")
        local cur0 = AgentView.cur
        AgentView.cur.staged_idx = 9
        AgentView.cur.id = 9
        AgentView.log_mark = 77
        AgentView.husk_seen.zz = { pos = { 1, 2, 3 } }
        Bot._PP.goal_lock.T = { sig = "cut" }
        SN.wb_rollback(cp)
        SN.owned_rollback(ocp)
        assert.is_nil(SN.writeback(), "nothing of the cut query is written back")
        assert.are.equal(cur0, AgentView.cur, "in place")
        assert.are.equal(1, AgentView.cur.id)
        assert.are.equal(1, AgentView.cur.staged_idx)
        assert.are_not.equal(77, AgentView.log_mark)
        assert.is_nil(AgentView.husk_seen.zz)
        assert.is_nil(Bot._PP.goal_lock.T)
        SN._last = nil
    end)
end)

describe("S178 round 3 TR -- unshipped = unreadable (the mirror side)", function()
    after_each(function()
        SN._traps, SN.trapped, SN.trap_hits = {}, {}, 0
        State.zz_unshipped, Bot.zz_unshipped, Bot._tried = nil, nil, nil
    end)

    it(
        "TR1. a field TTS holds and the snapshot did not ship reads nil and is counted; caches and constants are kept",
        function()
            State.zz_unshipped = "stale from the last decision"
            Bot.zz_unshipped = { stale = true }
            Bot._eval_cache = { keep = true }
            local keep_const = Bot.REMOTE_REFUSAL_CAP
            SN.install_traps({
                skipped = { State = { "zz_unshipped" }, Bot = { "zz_unshipped", "_eval_cache", "REMOTE_REFUSAL_CAP" } },
            }, {})
            assert.is_nil(State.zz_unshipped)
            assert.is_nil(Bot.zz_unshipped)
            assert.are.equal(2, SN.trap_hits)
            assert.are.equal(1, SN.trapped["State.zz_unshipped"])
            assert.are.same({ keep = true }, Bot._eval_cache, "a cache is this runtime's own")
            assert.are.equal(keep_const, Bot.REMOTE_REFUSAL_CAP, "a constant is the load-time one")
            -- a field the build writes first is read back without a trap
            State.zz_unshipped = 3
            assert.are.equal(3, State.zz_unshipped)
            assert.are.equal(2, SN.trap_hits)
            Bot._eval_cache = nil
        end
    )

    it("TR2. a withheld field (the other seat's) is nil without a trap", function()
        Bot._tried = { act = {}, names = { x = true } }
        SN.install_traps({ skipped = {} }, { ["~withheld"] = { "Bot._tried" } })
        assert.is_nil(Bot._tried)
        assert.are.equal(0, SN.trap_hits)
    end)

    it(
        "TR3. the capture withholds Bot._tried during the other seat's activation, ships it during the seat's own",
        function()
            blue_menu()
            Bot._tried = { act = State.current_activation, unit_id = "T", names = { a = true } }
            local own = SN.capture({ seat = "player2" })
            assert.is_truthy(own:find('"Bot._tried"', 1, true))
            State.current_activation = { unit_id = "R", ap = 2 }
            Bot._tried = { act = State.current_activation, unit_id = "R", names = { theirs = true } }
            local other = SN.capture({ seat = "player2" })
            -- (group 3, game KE) its identity ships (the activation, the unit), its names never: empty, read-trapped
            assert.is_nil(other:find("theirs", 1, true))
            assert.is_truthy(other:find("Bot._tried.names", 1, true))
            assert.is_truthy(other:find('"~withheld"', 1, true))
        end
    )

    it(
        "TR4. the bot's per-unit plans never ship (round 4: the mirror's own); an opponent-keyed cast plan not at all",
        function()
            blue_menu()
            Bot._PP.goal_lock = { T = { sig = "mine" }, R = { sig = "theirs-goal" } }
            Bot._route_read = { R = { key = "theirs-route" } }
            Bot._P.cache = { key = "x|2|0|player1|R", plans = { ["Trample Through"] = false } }
            local text = SN.capture({ seat = "player2" })
            -- (round 4, F-D) the per-unit plans are the mirror's own memory: none ships, the seat's own included
            assert.is_nil(text:find('"mine"', 1, true))
            assert.is_nil(text:find("theirs", 1, true))
            assert.is_nil(text:find("Trample Through", 1, true))
            Bot._P.cache = { key = "x|2|0|player2|T", plans = { ["Answer the Call"] = false } }
            assert.is_truthy(SN.capture({ seat = "player2" }):find("Answer the Call", 1, true), "the seat's own ships")
            Bot._PP.goal_lock, Bot._route_read, Bot._P.cache = {}, {}, nil
        end
    )

    it(
        "TR5. the journal ships as the seat may read it: a held line without its words, the other seat's walk too",
        function()
            blue_menu()
            AgentView.install("player2")
            local J = AgentView.J
            J.lines[#J.lines + 1] = { actor = "player1", kind = "decision", text = "SECRET-HELD-LINE", hidden = true }
            J.walk.player1 = {
                lines = { "SECRET-WALK-LINE" },
                by_type = { x = 1 },
                cast = true,
                id = 4,
                choice = "SECRET-CHOICE",
                d = { type = "zz_open", player_key = "player1", context = { card = "SECRET-CTX" } },
            }
            local text = SN.capture({ seat = "player2", settle = false })
            for _, s in ipairs({ "SECRET-HELD-LINE", "SECRET-WALK-LINE", "SECRET-CHOICE", "SECRET-CTX" }) do
                assert.is_nil(text:find(s, 1, true), s)
            end
            assert.is_truthy(text:find('"zz_open"', 1, true), "what the walk is about stays")
            J.walk.player1 = nil
        end
    )

    it("TR6. the other seat's decision context is dropped however it is reached (its context first, too)", function()
        blue_menu()
        local ctx = { hand = { "SECRET-CTX-CARD" } }
        -- the context is reached first through another root (the view's memory), the decision later
        -- (AgentView before Engagement in SN.ROOTS: the context is copied before the decision is met)
        AgentView.zz_first = ctx
        Engagement.zz_dec = { type = "zz_theirs", player_key = "player1", context = ctx }
        -- (round 4, E-B: a root's field ships only with a rule; the test's own fields are given one)
        SN.ALLOW.AgentView.zz_first, SN.ALLOW.Engagement.zz_dec = true, true
        SN.class_memo_reset() -- (shuffle) the rule memo must not outlive this edit
        local text = SN.capture({ seat = "player2" })
        SN.ALLOW.AgentView.zz_first, SN.ALLOW.Engagement.zz_dec = nil, nil
        SN.class_memo_reset() -- (shuffle) the rule memo must not outlive this edit
        AgentView.zz_first = nil
        Engagement.zz_dec = nil
        assert.is_truthy(text:find('"zz_theirs"', 1, true), "the decision itself ships")
        assert.is_nil(text:find("SECRET-CTX-CARD", 1, true))
    end)
end)

describe("S178 round 3 SH -- shapes, the guards one by one", function()
    it(
        "SH1. a whole number of its range: a negative cursor or mark is refused (it would read before a list)",
        function()
            blue_menu()
            AgentView.install("player2")
            for _, w in ipairs({
                '{"v":4,"seq":1,"w":{"AgentView.J.cursor.player2":{"root":-5,"tabs":[]}}}',
                '{"v":4,"seq":1,"w":{"AgentView.J.cursor.player2":{"root":1.5,"tabs":[]}}}',
                '{"v":4,"seq":1,"w":{"AgentView.cur":{"fields":{"staged_idx":{"root":0,"tabs":[]}}}}}',
                '{"v":4,"seq":1,"w":{"AgentView.cur":{"fields":{"staged_idx":{"root":{"x":"inf"},"tabs":[]}}}}}',
                '{"v":4,"seq":1,"w":{"AgentView.codes":{"root":{"r":1},"tabs":[[["unit","n_own","n_opp"],'
                    .. '[{"r":2},-1,0]],[[],[]]]}}}',
            }) do
                assert.is_false((SN.apply_writeback(w, "player2", {})), w)
            end
        end
    )

    it(
        "SH2. a seat field must be the agent's seat (Bot._M6S1.plan.pk; round 4: AgentView.C is the mirror's)",
        function()
            blue_menu()
            local p0 = Bot._M6S1.plan
            local ok = SN.apply_writeback(
                '{"v":4,"seq":1,"w":{"Bot._M6S1.plan":' .. SN.graph_text({ pk = "player1", target_id = "R" }) .. "}}",
                "player2",
                {}
            )
            assert.is_false(ok)
            assert.are.equal(p0, Bot._M6S1.plan)
            assert.is_true(
                (
                    SN.apply_writeback(
                        '{"v":4,"seq":1,"w":{"Bot._M6S1.plan":'
                            -- (round 5, REVIEW5A G-E: a record names every field its TTS reader needs; the bot's
                            -- own plan always carries its item)
                            -- (amended, S178 round 6 part two, REVIEW6A I-B write-back half: the plan's item is the
                            -- card the bot drops, a CARD_DB name, as RECIPES.equip_select writes it; a table is
                            -- refused)
                            .. SN.graph_text({ pk = "player2", item = "Winged Sandals", target_id = "R" })
                            .. "}}",
                        "player2",
                        {}
                    )
                )
            )
            Bot._M6S1.plan = p0
        end
    )

    it("SH3. a merge into a table the mirror made: made here, fresh", function()
        blue_menu()
        local private0 = AgentView.private
        AgentView.private = { player1 = {} }
        assert.is_true(
            (
                SN.apply_writeback(
                    -- (amended, S178 round 6 part two, REVIEW6A I-B write-back half: a line TTS never wrote is
                    -- refused, so the table the mirror made arrives empty: made here, fresh)
                    '{"v":4,"seq":1,"w":{"AgentView.private.player2":' .. SN.graph_text({}) .. "}}",
                    "player2",
                    {}
                )
            )
        )
        -- (amended, S178 round 8, VERIFY8 F1 / M-A: "take" -- an empty list names no told line: nothing is made)
        assert.is_nil(AgentView.private.player2)
        AgentView.private.player2 = 5
        assert.is_false(
            (
                SN.apply_writeback(
                    '{"v":4,"seq":1,"w":{"AgentView.private.player2":' .. SN.graph_text({ "b" }) .. "}}",
                    "player2",
                    {}
                )
            )
        )
        AgentView.private = private0
    end)

    it("SH4. each recipe checks its arguments for the seat", function()
        blue_menu()
        local function args(...)
            return { n = select("#", ...), ... }
        end
        assert.is_function((Bot.recipe_checked("charge_before", args("T", "R"), "player2")))
        assert.is_nil((Bot.recipe_checked("charge_before", args("R", "T"), "player2")), "another seat's charger")
        assert.is_nil((Bot.recipe_checked("charge_before", args("T", "nobody"), "player2")))
        assert.is_function((Bot.recipe_checked("zone_deliver", args(2, "player2"), "player2")))
        assert.is_nil((Bot.recipe_checked("zone_deliver", args(2, "player1"), "player2")))
        assert.is_nil((Bot.recipe_checked("zone_deliver", args("a b", "player2"), "player2")))
        assert.is_function(
            (Bot.recipe_checked("spell_before", args("player2", { card_name = "Healing Light" }), "player2"))
        )
        assert.is_nil((Bot.recipe_checked("spell_before", args("player1", { card_name = "Healing Light" }), "player2")))
        assert.is_nil((Bot.recipe_checked("spell_before", args("player2", { card_name = "No Such Card" }), "player2")))
        -- (round 6, REVIEW6A I-B, amended: a skill name is one the bot plays, Bot.SKILL_KINDS; "x" is now refused)
        local sk = "Heal"
        assert.is_string(Bot.SKILL_KINDS[sk], "fixture: a skill of the bot's table")
        assert.is_function(
            (
                Bot.recipe_checked(
                    "skill_before",
                    args(
                        "T",
                        { name = sk, target_id = "R" },
                        "skill:" .. sk .. "@" .. tostring(State.current_activation.ap)
                    ),
                    "player2"
                )
            )
        )
        assert.is_nil((Bot.recipe_checked("skill_before", args("T", { name = "x", target_id = "R" }), "player2")))
        -- (REVIEW3A D-C) a tried key that is not this skill's is refused
        assert.is_nil((Bot.recipe_checked("skill_before", args("T", { name = "x", target_id = "R" }, "k"), "player2")))
        assert.is_nil((Bot.recipe_checked("skill_before", args("R", { name = "x" }), "player2")))
        assert.is_nil((Bot.recipe_checked("skill_before", args("T", { name = "x", target_id = "nobody" }), "player2")))
        assert.is_function((Bot.recipe_checked("stage_deliver", args("player2", RAIDER), "player2")))
        assert.is_nil((Bot.recipe_checked("stage_deliver", args("player1", RAIDER), "player2")))
        assert.is_function((Bot.recipe_checked("av_equip", args("Healing Light", "T", "player2"), "player2")))
        assert.is_nil((Bot.recipe_checked("av_equip", args("Healing Light", "R", "player2"), "player2")))
        -- (round 6, I-B, amended: the tried key is that kind's own at the activation's AP; "k" is now refused)
        local fk = "relic:fang_melee@" .. tostring(State.current_activation.ap)
        assert.is_function((Bot.recipe_checked("s2_arm", args("fang", fk, { target_id = "R" }), "player2")))
        assert.is_nil((Bot.recipe_checked("s2_arm", args("fang", "k", { target_id = "R" }), "player2")))
        assert.is_nil((Bot.recipe_checked("s2_arm", args("fang", "k", { f = function() end }), "player2")))
        assert.is_nil((Bot.recipe_checked("no_such", args(), "player2")))
        assert.is_nil((Bot.recipe_checked("charge_before", { n = 2, "T", "R", extra = 1 }, "player2")))
    end)
end)

describe("S178 round 3 TR7", function()
    it("TR7. the other seat's tried set left over at the start of the seat's own activation is withheld", function()
        blue_menu()
        Bot._tried = { act = { unit_id = "R" }, unit_id = "R", names = { THEIRS_TRIED = true } }
        local text = SN.capture({ seat = "player2" })
        assert.is_nil(text:find("THEIRS_TRIED", 1, true))
        assert.is_truthy(text:find('"~withheld"', 1, true))
        -- the write-back of the seat's own fresh set is taken (its own activation)
        assert.is_true(
            (
                SN.apply_writeback(
                    -- (round 5, G-E: the tried set always carries its names, as _activation_sync makes it)
                    '{"v":4,"seq":1,"w":{"Bot._tried":{"root":{"r":1},"tabs":'
                        .. '[[["unit_id","act","names"],["T",{"a":"act"},{"r":2}]],[[],[]]]}}}',
                    "player2",
                    {}
                )
            )
        )
        assert.are.equal(State.current_activation, Bot._tried.act)
        Bot._tried = nil
    end)
end)

describe("S178 round 3 TR8", function()
    it("TR8. the other seat's cast plan ships as who casts what only (M5.caster_of), never its targets", function()
        blue_menu()
        Bot._cast_plan =
            { pk = "player1", card_name = "Healing Light", point_plan = { SECRET_POINT = 1 }, harmful = true }
        -- (REVIEW4A E-C) while the cast is not under way in the open the plan is withheld whole (the card having
        -- left the hand is no such proof: round 4)
        State.players.player1.hand = {}
        local held = SN.capture({ seat = "player2" })
        assert.is_nil(held:find('"Bot._cast_plan":', 1, true))
        assert.is_nil(held:find("Healing Light", 1, true))
        -- a public cast (a decision in front names it): who casts what, never its targets
        local d0 = State.pending_decision
        -- (S178 round 7, REVIEW7A L-G) amended: "State.decision_queue" is no engine field (the queue is
        -- State._decision_queue, which never ships); the cast's prompt is put IN FRONT, the case the rule reads
        State.pending_decision = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = { card_name = "Healing Light" },
        }
        local text = SN.capture({ seat = "player2" })
        State.pending_decision = d0
        assert.is_nil(text:find("SECRET_POINT", 1, true))
        assert.is_truthy(text:find('"Bot._cast_plan"', 1, true))
        assert.is_truthy(text:find("Healing Light", 1, true))
        Bot._cast_plan = nil
    end)
end)

describe("S178 round 3 RD -- rows as data, more guards", function()
    it("RD1. a row naming a live table (an anchor) is no form a row has: the write-back is refused", function()
        blue_menu()
        local ok, why = SN.apply_writeback(
            '{"v":4,"seq":1,"w":{},"rows":{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["o"],[{"r":3}]],'
                .. '[["label","send"],["x",{"a":"units"}]]]}}',
            "player2",
            {}
        )
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find("live table", 1, true))
    end)

    it("RD2. an equip onto a unit that is not the seat's is refused", function()
        blue_menu()
        -- (round 6, REVIEW6A I-A, amended: an equip row binds to deploy_equip_select, where the equip rows are made)
        local item = { pk = "player2", decision = { type = "deploy_equip_select", player_key = "player2" } }
        local ok = pcall(
            AgentView.rows_from_data,
            item,
            { { o = { label = "e", equip = { card = "Healing Light", uid = "R" } } } },
            "player2"
        )
        assert.is_false(ok)
        local ok2 = pcall(
            AgentView.rows_from_data,
            item,
            { { o = { label = "e", equip = { card = "Healing Light", uid = "T" } } } },
            "player2"
        )
        assert.is_true(ok2)
    end)

    it("RD3. a recipe with no check of its own is never made from outside data", function()
        Bot.RECIPES.zz_unchecked = function() end
        local fn = Bot.recipe_checked("zz_unchecked", { n = 0 }, "player2")
        Bot.RECIPES.zz_unchecked = nil
        assert.is_nil(fn)
    end)
end)
