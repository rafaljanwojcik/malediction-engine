-- luacheck: ignore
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

-- =========================================================================
-- REVIEW 3a (adversarial): each test asserts the SAFE outcome; red = finding.
-- =========================================================================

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

describe("S178 r3 REVIEW3A H -- hidden information in the snapshot", function()
    after_each(function()
        Bot._m6_plan, Bot._cast_plan, Bot._charge_plan, Bot._tried = nil, nil, nil, nil
        Bot._skill_plan, Bot._cost_pick = nil, nil
    end)

    it("H1. the opponent bot's _m6_plan (a hand spell it means to feed Spelleater) never ships", function()
        red_activation()
        -- the opponent bot's own menu answer `before` (bot.lua 19406: s2_arm "spelleater", spell = a dead hand spell)
        Bot.recipe("s2_arm", "spelleater", "relic|spelleater", { spell_name = SECRET_HAND })()
        assert.are.equal(SECRET_HAND, Bot._m6_plan.spell_name, "fixture: the plan is armed")
        local t1 = SN.capture({ seat = "player2" })
        assert.is_truthy(SN.is_redacted_text(t1), "fixture: the redaction ran (the hand is placeholders)")
        -- Red's relic use did not happen (refused / cancelled / Passed): the card is still in Red's hand, and Blue's
        -- activation begins
        blue_after_red()
        local t2 = SN.capture({ seat = "player2" })
        assert.are.same({ SECRET_HAND }, State.players.player1.hand)
        local during = t1:find(SECRET_HAND, 1, true) ~= nil
        local later = t2:find(SECRET_HAND, 1, true) ~= nil
        assert.is_false(
            during or later,
            "Red's hand card ships in Blue's snapshot at "
                .. where(t1, SECRET_HAND)
                .. " / "
                .. where(t2, SECRET_HAND)
                .. " (during Red's activation: "
                .. tostring(during)
                .. ", at Blue's own menu: "
                .. tostring(later)
                .. ")"
        )
    end)

    it("H1b. the opponent bot's fang target plan (_m6_plan.target_id: its private target) never ships", function()
        red_activation()
        Bot.recipe("s2_arm", "fang", "relic|fang", { target_id = "T", attack_type = "melee" })()
        local t = SN.capture({ seat = "player2" })
        local g = SN.decode(t)
        assert.is_nil(g.roots["Bot._m6_plan"], "Bot._m6_plan of player1 (kind fang, target T) is in Blue's snapshot")
    end)

    it("H2. a cast plan left by the opponent's CANCELLED cast names a card still in its hand: never ships", function()
        red_activation()
        -- the opponent bot's menu answer `before` for a cast (bot.lua 5735: spell_before) ...
        Bot.recipe("spell_before", "player1", { card_name = SECRET_HAND })()
        assert.are.equal(SECRET_HAND, Bot._cast_plan.card_name)
        -- ... and its walk was cancelled (no target): the card stays in hand, nothing clears the plan (only
        -- bot.lua _activation_sync does, when the BOT next acts); Blue's activation begins
        blue_after_red()
        assert.are.same({ SECRET_HAND }, State.players.player1.hand)
        local t = SN.capture({ seat = "player2" })
        assert.is_nil(
            t:find(SECRET_HAND, 1, true),
            "Red's unplayed hand card (its cancelled cast) ships in Blue's snapshot at " .. where(t, SECRET_HAND)
        )
    end)

    it("H3. the opponent bot's charge plan (_charge_plan: its unit and target) never ships", function()
        red_activation()
        Bot.recipe("charge_before", "R", "T")()
        local g = SN.decode(SN.capture({ seat = "player2" }))
        assert.is_nil(g.roots["Bot._charge_plan"], "Bot._charge_plan of player1's charge is in Blue's snapshot")
    end)
end)

describe("S178 r3 REVIEW3A T -- hostile write-backs that FIT their shapes", function()
    local saved_av
    before_each(function()
        saved_av = {}
        for _, k in ipairs({ "mastery_hist", "husk_seen", "_decks", "_stage_next", "_stage_no", "private" }) do
            saved_av[k] = AgentView[k]
        end
    end)
    after_each(function()
        for k, v in pairs(saved_av) do
            AgentView[k] = v
        end
        AgentView.mastery_hist = {}
        Bot._dp_kept = {}
        Bot._tried = nil
    end)

    ---Pair, Blue's menu, the rows; then apply `w` (path -> body text); then every TTS-local build that can follow a
    ---mirror failure: the rows, the body, the queries. Returns ok, refusal, the list of builds that threw.
    local LEVEL = nil
    local function try(path, body)
        pair_from_menu()
        if LEVEL then
            Bot._levels = { player2 = LEVEL }
        end
        AgentLink.mirror = false
        State.round = 3
        blue_menu()
        tick()
        local cur = Bot._remote.cur
        local text = '{"v":4,"seq":1,"w":{"' .. path .. '":' .. body .. "}}"
        local ok, why = SN.apply_writeback(text, "player2", { item = cur.item, seq = 0 })
        local broke = {}
        if ok then
            local okr, e1 = pcall(AgentView.rows, cur.item, "local")
            if not okr then
                broke[#broke + 1] = "rows: " .. tostring(e1)
            end
            local okp, e2 = pcall(AgentView.payload, Bot._RM.packet(cur))
            if not okp then
                broke[#broke + 1] = "payload: " .. tostring(e2)
            elseif type(e2) ~= "table" then
                broke[#broke + 1] = "payload refused: " .. tostring(select(2, AgentView.payload(Bot._RM.packet(cur))))
            end
            for _, q in ipairs({
                { op = "view" },
                { op = "deck" },
                { op = "threats" },
                { op = "husks" },
                { op = "kill_plan", target = "all" },
                { op = "combos" },
            }) do
                AgentView.C.me = "player2"
                local okq, e3 = pcall(AgentView.query, q)
                if not okq then
                    broke[#broke + 1] = "query " .. q.op .. ": " .. tostring(e3)
                end
            end
        end
        State.pending_decision = nil
        State.current_activation = nil
        web.reqs = {}
        AgentLink.disarm()
        return ok, why, broke
    end

    local CASES = {
        -- a round's totals as a number (data(2) allows a scalar): AB.race_trend indexes it
        { "AgentView.mastery_hist", '{"root":{"r":1},"tabs":[[[2],[5]]]}' },
        { "AgentView.mastery_hist", '{"root":{"r":1},"tabs":[[[2],[{"r":2}]],[["player2"],["many"]]]}' },
        -- a seen husk's pos as a number (POS allows scalars)
        { "AgentView.husk_seen", '{"root":{"r":1},"tabs":[[["husk_x"],[{"r":2}]],[["pos"],[7]]]}' },
        -- the deck guide text as a number / boolean (data(0)): AB.deck_combos calls :gmatch on it
        { "AgentView._decks", '{"root":7,"tabs":[]}' },
        { "AgentView._decks", '{"root":true,"tabs":[]}' },
        -- the gated list's entries as scalars (data(3))
        { "AgentView.cur", '{"fields":{"gated":{"root":{"r":1},"tabs":[[[1],[5]]]}}}' },
        { "AgentView.cur", '{"fields":{"no_target":{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["x"],[1]]]}}}' },
        { "AgentView.cur", '{"fields":{"cast_warning":{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["x"],[1]]]}}}' },
        { "AgentView.cur", '{"fields":{"forced":{"root":{"r":1},"tabs":[[["x"],[1]]]}}}' },
        { "AgentView.cur", '{"fields":{"complete":{"root":"yes","tabs":[]}}}' },
        { "AgentView.cur", '{"fields":{"staged_idx":{"root":99999,"tabs":[]}}}' },
        -- the journal cursor past its end / far past it
        { "AgentView.J.cursor.player2", '{"root":1000000000,"tabs":[]}' },
        { "AgentView.log_mark", '{"root":1000000000,"tabs":[]}' },
        { "AgentView._known_mark", '{"root":1000000000,"tabs":[]}' },
        -- the deploy-point memory: names as a number
        { "Bot._dp_kept.player2", '{"root":{"r":1},"tabs":[[["round","epoch","names"],[3,1,5]]]}' },
        -- the joint / block / close memories as a scalar or a wrong-shaped table
        { "Bot._PP.joint_mem.player2", '{"root":5,"tabs":[]}' },
        { "Bot._PP.block_mem.player2", '{"root":"x","tabs":[]}' },
        { "Bot._PP.close_mem.player2", '{"root":true,"tabs":[]}' },
        { "Bot._PP.bid_focus_of.player2", '{"root":5,"tabs":[]}' },
        { "Bot._PP.bid_made.player2", '{"root":5,"tabs":[]}' },
        { "Bot._M6S1.tried.player2", '{"root":5,"tabs":[]}' },
        { "AgentView._place_listed_refused", '{"root":5,"tabs":[]}' },
        { "AgentView._stage_next", '{"root":{"r":1},"tabs":[[["player2"],[99999]]]}' },
        { "AgentView.private.player2", '{"root":{"r":1},"tabs":[[[1],[5]]]}' },
        { "AgentView.C", '{"fields":{"log":{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["x"],[1]]]}}}' },
        {
            "AgentView.C",
            '{"fields":{"answers":{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["label","value"],["x",1]]]}}}',
        },
        { "AgentView.C", '{"fields":{"held_bids":{"root":{"r":1},"tabs":[[[1],[5]]]}}}' },
        { "AgentView.C", '{"fields":{"piloted_seats":{"root":{"r":1},"tabs":[[["player2"],[5]]]}}}' },
        { "Bot._level_hits.player2", '{"root":{"r":1},"tabs":[[["x"],[1e300]]]}' },
    }

    it("T1h. (Hard levels for the seat) joint/close/block memories as scalars", function()
        LEVEL = "hard"
        local found = {}
        for _, c in ipairs(CASES) do
            local ok, why, broke = try(c[1], c[2])
            if ok and #broke > 0 then
                found[#found + 1] = c[1] .. " " .. c[2] .. " :: " .. table.concat(broke, " | ")
            end
            for k, v in pairs(saved_av) do
                AgentView[k] = v
            end
            AgentView.mastery_hist = {}
            AgentView.cur = { id = 0 }
            AgentView.C.log, AgentView.C.answers, AgentView.C.held_bids = {}, nil, {}
            AgentView.C.piloted_seats = nil
            AgentView.J.cursor = {}
            Bot._dp_kept = {}
            Bot._PP.joint_mem, Bot._PP.block_mem, Bot._PP.close_mem = {}, {}, {}
            Bot._PP.bid_focus_of, Bot._PP.bid_made = {}, {}
            Bot._M6S1.tried = {}
            Bot._level_hits = {}
        end
        LEVEL = nil
        for _, f in ipairs(found) do
            local _ = ("  HARD BROKE: " .. f)
        end
        assert.are.equal(0, #found, table.concat(found, " || "))
    end)

    it("T3. a write-back cannot touch the OTHER seat's bot memory (Bot._M6S1.plan is one shared slot)", function()
        blue_menu()
        Bot._M6S1.plan = { pk = "player1", item = "Great Shield", target_id = "R" }
        local ok =
            SN.apply_writeback('{"v":4,"seq":1,"w":{"Bot._M6S1.plan":{"root":{"z":1},"tabs":[]}}}', "player2", {})
        local after = Bot._M6S1.plan
        Bot._M6S1.plan = nil
        assert.is_false(ok and after == nil, "the agent's mirror cleared the opponent bot's equip plan (player1)")
    end)

    it("T1. a write-back that fits its declared shape never breaks a later TTS-local build", function()
        local found, refused = {}, {}
        for _, c in ipairs(CASES) do
            local ok, why, broke = try(c[1], c[2])
            if not ok then
                refused[#refused + 1] = c[1] .. " " .. c[2] .. " -> " .. tostring(why)
            elseif #broke > 0 then
                found[#found + 1] = c[1] .. " " .. c[2] .. "\n      " .. table.concat(broke, "\n      ")
            end
            for k, v in pairs(saved_av) do
                AgentView[k] = v
            end
            AgentView.mastery_hist = {}
            AgentView.cur = { id = 0 }
            AgentView.C.log, AgentView.C.answers, AgentView.C.held_bids = {}, nil, {}
            AgentView.C.piloted_seats = nil
            AgentView.J.cursor = {}
            Bot._dp_kept = {}
            Bot._PP.joint_mem, Bot._PP.block_mem, Bot._PP.close_mem = {}, {}, {}
            Bot._PP.bid_focus_of, Bot._PP.bid_made = {}, {}
            Bot._M6S1.tried = {}
            Bot._level_hits = {}
        end
        local _ = ("\n[REV3a T1] refused (shape check worked): " .. #refused)
        for _, r in ipairs(refused) do
            local _ = ("  refused: " .. r)
        end
        local _ = ("[REV3a T1] ACCEPTED and then broke a TTS-local build: " .. #found)
        for _, f in ipairs(found) do
            local _ = ("  BROKE: " .. f)
        end
        assert.are.equal(0, #found, table.concat(found, "\n"))
    end)

    it("T2. all or nothing: a reply whose rows are refused leaves no write-back applied", function()
        local real_code = SN.CODE
        SN.CODE = STAMP
        stub(Setup, "start_standard", function() end)
        _G.setupVsAgent({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false, mirror = { stamp = STAMP } })
        Bot.stop()
        State.set_bot_driving(true)
        SN.CODE = real_code
        AgentView.mastery_hist = {}
        blue_menu()
        tick()
        local st = Bot.remote_status()
        -- a well-formed write-back (the seat's own mastery memory) + rows that are refused (a call)
        local rows =
            '{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["o"],[{"r":3}]],[["label","call"],["x","not a function"]]]}'
        local text = '{"ok":true,"id":'
            .. st.id
            .. ',"serial":'
            .. AgentLink.mirror_serial
            .. ',"writeback":{"v":4,"seq":1,"w":{"AgentView.mastery_hist":{"root":{"r":1},"tabs":[[[77],[{"r":2}]],'
            .. '[["player1","player2"],[1,2]]]}},"rows":'
            .. rows
            .. "}}"
        local snaps = open("/snapshot")
        if #snaps == 0 then
            pending("no /snapshot was posted in this set-up (mirror off)")
            return
        end
        reply(snaps[#snaps], 200, text)
        assert.is_nil(AgentView.mastery_hist[77], "the write-back of a reply whose rows were refused was applied")
    end)
end)

describe("S178 r3 REVIEW3A H2b -- through the real AgentLink path (the /snapshot POST body)", function()
    it(
        "H2b. Blue's own menu after Red's cancelled cast and Spelleater plan: the POSTed snapshot names Red's hand card",
        function()
            local real_code = SN.CODE
            SN.CODE = STAMP
            stub(Setup, "start_standard", function() end)
            _G.setupVsAgent({ color = "Red" })
            _G.onAgentCodeChanged(nil, "123456")
            _G.onAgentPair(nil)
            reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
            reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false, mirror = { stamp = STAMP } })
            Bot.stop()
            State.set_bot_driving(true)
            red_activation()
            Bot.recipe("spell_before", "player1", { card_name = SECRET_HAND })()
            blue_after_red()
            tick()
            local snaps = all("/snapshot")
            SN.CODE = real_code
            assert.is_true(#snaps > 0, "fixture: a snapshot was posted: " .. trail())
            local body = snaps[#snaps].data
            assert.are.same({ SECRET_HAND }, State.players.player1.hand)
            assert.is_true(SN.is_redacted_text(body), "fixture: the redaction ran")
            assert.is_nil(body:find(SECRET_HAND, 1, true), "the POSTed snapshot names Red's hand card " .. SECRET_HAND)
            Bot._cast_plan, Bot._m6_plan = nil, nil
        end
    )
end)

describe("S178 r3 REVIEW3A T4 -- what joint_mem = 5 does to a later TTS build", function()
    it("T4. Bot._PP.joint_mem.player2 = 5 (fits data(8)) makes the seat's own bot list throw", function()
        blue_menu()
        local ok =
            SN.apply_writeback('{"v":4,"seq":1,"w":{"Bot._PP.joint_mem.player2":{"root":5,"tabs":[]}}}', "player2", {})
        -- (REVIEW3A m-2 fixed: the memory is a table; a scalar is refused -- the safe outcome)
        if not ok then
            return
        end
        local okj, err = pcall(Bot._PP.joint, "player2")
        Bot._PP.joint_mem = {}
        local _ = ("\n[REV3a T4] PP.joint after the write: ok=" .. tostring(okj) .. " " .. tostring(err))
        assert.is_true(okj, "PP.joint throws after a shape-valid write-back: " .. tostring(err))
    end)
end)

describe("S178 r3 REVIEW3A T5 -- a mirror-made recipe reaching into the OPPONENT bot's activation memory", function()
    after_each(function()
        Bot._tried, Bot._cast_plan, Bot._skill_plan, Bot._cost_pick = nil, nil, nil, nil
    end)

    it(
        "T5. during Red's activation (Blue answering e.g. a swift window) skill_before / spell_before are refused",
        function()
            red_activation()
            -- the opponent bot's own state for its activation: its tried set and its cast plan in flight
            Bot.recipe("spell_before", "player1", { card_name = SECRET_HAND })()
            local red_tried = Bot._tried
            assert.are.equal(State.current_activation, red_tried.act, "fixture: Red's own tried set")
            local key = "spell:Fireball@" .. tostring(State.current_activation.ap)
            local fn1 = Bot.recipe_checked("skill_before", { n = 3, "T", { name = "Smite" }, key }, "player2")
            local fn2 = Bot.recipe_checked("spell_before", { n = 2, "player2", { card_name = "Diehard" } }, "player2")
            if fn1 then
                fn1()
            end
            if fn2 then
                fn2()
            end
            local polluted = red_tried.names[key] == true
            local clobbered = Bot._cast_plan and Bot._cast_plan.pk ~= "player1"
            local _ = (
                "\n[REV3a T5] skill_before accepted: "
                .. tostring(fn1 ~= nil)
                .. ", spell_before accepted: "
                .. tostring(fn2 ~= nil)
                .. "; Red's tried set now holds '"
                .. key
                .. "': "
                .. tostring(polluted)
                .. "; Red's cast plan now: "
                .. tostring(Bot._cast_plan and Bot._cast_plan.pk)
                .. " "
                .. tostring(Bot._cast_plan and Bot._cast_plan.card_name)
            )
            assert.is_false(
                polluted or clobbered or false,
                "a mirror recipe wrote the opponent bot's activation memory"
            )
        end
    )
end)

describe(
    "S178 r3 REVIEW3A T5b -- the same through AgentView.rows_from_data (a Blue item during Red's activation)",
    function()
        after_each(function()
            Bot._tried, Bot._cast_plan, Bot._skill_plan, Bot._cost_pick = nil, nil, nil, nil
        end)
        it("T5b. a mirror row's `before` cannot write Red's tried set", function()
            red_activation()
            Bot.recipe("spell_before", "player1", { card_name = SECRET_HAND })()
            local red_tried = Bot._tried
            local key = "spell:" .. SECRET_HAND .. "@" .. tostring(State.current_activation.ap)
            -- (port note: the fixture's own spell_before above marks this very key in Red's set: cleared, so the
            -- assertion sees only what the mirror's row writes; the reviewer's repro was red by its own fixture)
            red_tried.names[key] = nil
            -- Blue's decision during Red's activation (a swift window), as the mirror's rows answer it: one row, a Pass
            local item =
                { pk = "player2", decision = { type = "swift_reaction", player_key = "player2", context = {} } }
            local wb = '{"v":4,"seq":1,"w":{},"rows":{"root":{"r":1},"tabs":[[[1],[{"r":2}]],[["o","a"],[{"r":3},{"r":4}]],'
                .. '[["label","i"],["pass",1]],[["label","value","before"],["pass",{"nil":true},'
                .. '{"rcp":"skill_before","args":{"r":5}}]],[["n",1,2,3],[3,"T",{"r":6},"'
                .. key
                .. '"]],[["name"],["Smite"]]]}}'
            local ok, why, rows = SN.apply_writeback(wb, "player2", {})
            assert.is_true(ok, tostring(why))
            -- (the safe outcome: the row is refused -- the recipe checks the activation -- or its before writes nothing)
            local okr, built = pcall(AgentView.rows_from_data, item, rows, "player2")
            if okr then
                built[1].before()
            end
            assert.is_nil(
                red_tried.names[key],
                "a mirror-made row's before marked Red's own spell " .. SECRET_HAND .. " as tried in Red's activation"
            )
        end)
    end
)

describe("S178 r3 REVIEW3A fixes -- cover", function()
    after_each(function()
        Bot._m6_plan, Bot._cast_plan, Bot._charge_plan, Bot._tried = nil, nil, nil, nil
        Bot._skill_plan, Bot._cost_pick = nil, nil
        Bot._M6S1.plan = nil
    end)

    it("RA-1 (M6). av_equip for the other seat is refused", function()
        red_activation()
        assert.is_nil((Bot.recipe_checked("av_equip", { n = 3, SECRET_HAND, "T", "player1" }, "player2")))
        assert.is_nil((Bot.recipe_checked("av_equip", { n = 3, SECRET_HAND, "R", "player2" }, "player2")))
    end)

    it("RA-2 (M11). a tried set of another activation (a stale set) is withheld even in the seat's own", function()
        red_activation()
        Bot.recipe("spell_before", "player1", { card_name = SECRET_HAND })()
        blue_after_red()
        -- Bot._tried is still Red's (the bot has not synced): its act is not the current activation
        assert.are_not.equal(State.current_activation, Bot._tried.act)
        local g = SN.decode(SN.capture({ seat = "player2" }))
        assert.is_nil(g.roots["Bot._tried"])
    end)

    it("RA-3 (M19). s2_arm refuses outside the seat's own activation", function()
        red_activation()
        assert.is_nil((Bot.recipe_checked("s2_arm", { n = 3, "fang", "k", { target_id = "R" } }, "player2")))
    end)

    it(
        "RA-4 (D-C). spell / skill / charge recipes refuse in the other seat's activation; a skill key must be its own",
        function()
            red_activation()
            assert.is_nil(
                (Bot.recipe_checked("spell_before", { n = 2, "player2", { card_name = "Diehard" } }, "player2"))
            )
            assert.is_nil((Bot.recipe_checked("skill_before", { n = 3, "T", { name = "Smite" } }, "player2")))
            assert.is_nil((Bot.recipe_checked("charge_before", { n = 2, "T", "R" }, "player2")))
            assert.is_nil((Bot.recipe_checked("arm_plan", { n = 2, "player2", "Diehard" }, "player2")))
            -- (the one census case: the seat's own Chaotic Impulse prompt, for its revealed card)
            State.pending_decision =
                { type = "chaotic_impulse", player_key = "player2", context = { card = "Diehard" } }
            assert.is_function((Bot.recipe_checked("arm_plan", { n = 2, "player2", "Diehard" }, "player2")))
            assert.is_nil((Bot.recipe_checked("arm_plan", { n = 2, "player2", "Healing Light" }, "player2")))
            State.pending_decision = nil
            blue_after_red()
            local ap = State.current_activation.ap
            assert.is_function((Bot.recipe_checked("skill_before", { n = 3, "T", { name = "Smite" } }, "player2")))
            assert.is_function(
                (
                    Bot.recipe_checked(
                        "skill_before",
                        { n = 3, "T", { name = "Smite" }, "skill:Smite@" .. ap },
                        "player2"
                    )
                )
            )
            assert.is_function(
                (
                    Bot.recipe_checked(
                        "skill_before",
                        { n = 3, "T", { name = "Smite" }, "granted_skill:T:Smite@2" },
                        "player2"
                    )
                )
            )
            assert.is_nil(
                (
                    Bot.recipe_checked(
                        "skill_before",
                        { n = 3, "T", { name = "Smite" }, "spell:Fireball@" .. ap },
                        "player2"
                    )
                )
            )
            assert.is_nil(
                (
                    Bot.recipe_checked(
                        "skill_before",
                        { n = 3, "T", { name = "Smite" }, "granted_skill:R:Smite@2" },
                        "player2"
                    )
                )
            )
        end
    )

    it(
        "RA-5 (round 4, F-G / E-C). TTS reads the cast plan as before; the snapshot ships it only while its cast is public",
        function()
            red_activation()
            Bot._cast_plan = { pk = "player1", card_name = SECRET_HAND }
            -- (REVIEW4B F-G) TTS: the plan names its caster, as before the mirror (a second copy in hand changes nothing)
            assert.are.equal("player1", Bot._M5.caster_of(SECRET_HAND))
            local g = SN.decode(SN.capture({ seat = "player2" }))
            assert.is_nil(g.roots["Bot._cast_plan"], "not under way in the open: withheld")
            State.pending_decision = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = { card_name = SECRET_HAND },
            }
            g = SN.decode(SN.capture({ seat = "player2" }))
            assert.is_not_nil(g.roots["Bot._cast_plan"], "a public cast ships as who casts what")
            State.pending_decision = nil
        end
    )

    it("RA-6 (D-A). a slot of the other seat is withheld, listed, and not writable", function()
        red_activation()
        Bot._charge_plan = { unit_id = "R", target_id = "T" }
        Bot._M6S1.plan = { pk = "player1", item = "Great Shield", target_id = "R" }
        local text = SN.capture({ seat = "player2" })
        local g = SN.decode(text)
        assert.is_nil(g.roots["Bot._charge_plan"])
        local wh = {}
        local ws = g.roots["~withheld"]
        for _, p in ipairs(SN.materialize(g)["~withheld"] or {}) do
            wh[p] = true
        end
        assert.is_true(wh["Bot._charge_plan"], "listed")
        assert.is_true(wh["Bot._M6S1.plan"], "listed")
        assert.is_not_nil(ws)
        local ok =
            SN.apply_writeback('{"v":4,"seq":1,"w":{"Bot._M6S1.plan":{"root":{"z":1},"tabs":[]}}}', "player2", {})
        assert.is_false(ok)
        assert.are.equal("player1", Bot._M6S1.plan.pk)
    end)
    it("RA-7 (D-E). a scalar memory of whichever seat computed it last (last_swing_focus) never ships", function()
        red_activation()
        Bot._PP.last_swing_focus = "T"
        local g = SN.decode(SN.capture({ seat = "player2" }))
        Bot._PP.last_swing_focus = nil
        local wh = {}
        for _, p in ipairs(SN.materialize(g)["~withheld"] or {}) do
            wh[p] = true
        end
        assert.is_true(wh["Bot._PP.last_swing_focus"])
        local pp = SN.materialize(g)["Bot._PP"]
        assert.is_nil(pp and rawget(pp, "last_swing_focus"))
    end)
    it("RA-8. the other seat's CURRENT tried set ships as its identity, names empty and read-trapped", function()
        red_activation()
        Bot.recipe("spell_before", "player1", { card_name = SECRET_HAND })()
        local text = SN.capture({ seat = "player2" })
        assert.is_nil(text:find(SECRET_HAND, 1, true), "no name of Red tried set: " .. where(text, SECRET_HAND))
        local g = SN.decode(text)
        local vals = SN.materialize(g)
        local t = vals["Bot._tried"]
        assert.is_table(t)
        assert.are.equal(State.current_activation.unit_id, t.unit_id)
        assert.is_nil(next(t.names))
        local wh = {}
        for _, p in ipairs(vals["~withheld"] or {}) do
            wh[p] = true
        end
        assert.is_true(wh["Bot._tried.names"])
        -- the far side: a read of a name is a counted trap, a write goes in
        local real = Bot._tried
        Bot._tried = t
        local hits0 = SN.trap_hits
        SN.install_nested_traps(vals)
        local _ = t.names["spell:x@2"]
        assert.are.equal(hits0 + 1, SN.trap_hits)
        t.names.k = true
        assert.is_true(t.names.k)
        Bot._tried = real
    end)
end)
