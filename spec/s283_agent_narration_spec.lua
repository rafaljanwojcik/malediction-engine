-- S283 (2026-12-23): the table narrates what the agent is doing (docs/dev/agent_bridge.md "The table narrates what
-- the agent is doing"). Every /poll reply of the connector may carry `activity` {key, age_s} -- the agent's last
-- command as one fixed key -- and `plan_done` once; lua/agent_link.lua turns the key into words (AL.NARRATION) on
-- the thinking line: "Blue (Agent) is weighing an attack... 0:12". An activity is fresh for 6 s (its age plus the
-- time since the reply), a line stays at least 2 s, the not-paired / lost / stuck / game-over lines keep priority,
-- and an unknown key or no activity at all reads the plain "is thinking..." line. The connector's half is
-- scripts/agent_bridge/tests/test_narration.py. The harness is spec/s156_agent_link_spec.lua's (a scripted
-- WebRequest, the real engine's Blue menu).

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

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local TOKEN = "tok_S283_secret_0123456789abcdef"

local saved = {}
local said
local attrs
local web
local now

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name)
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
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
end

local function install_web()
    web = { reqs = {} }
    _G.WebRequest = {
        custom = function(url, _method, _download, data, headers, cb)
            local r = {
                url = url,
                data = data,
                headers = headers or {},
                cb = cb,
                route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$"),
            }
            r.body = AgentLink.decode(data)
            table.insert(web.reqs, r)
            return {}
        end,
    }
end

local function last(route)
    local l = nil
    for _, r in ipairs(web.reqs) do
        if not r.done and r.route == route then
            l = r
        end
    end
    return l
end

local function reply(r, code, body)
    assert(r, "no such request")
    assert(not r.done, "a request is answered once")
    r.done = true
    local text = type(body) == "table" and AgentView.json(body) or body
    r.cb({ is_done = true, is_error = code >= 400, response_code = code, text = text or "" })
end

local function tick(n)
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        Bot.tick()
    end
end

local function wait_s(s)
    tick(math.floor(s / Bot.TICK_SECONDS))
    AgentLink.pump()
end

local function blue_menu()
    card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.active_player = "player2"
    State.initiative = "player2"
    Engagement.update()
    local res = Actions.begin_activation("T")
    assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
    Phases._prompt_action()
    local d = State.pending_decision
    assert(d and d.type == "action_choose_action" and d.player_key == "player2", "fixture: Blue's menu")
end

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

---Blue's menu up, the thinking line counting (12 s), a poll open.
local function waiting_blue()
    pair_from_menu()
    blue_menu()
    tick()
    local d = last("/decision")
    if d then
        reply(d, 200, { ok = true })
    end
    wait_s(12)
    assert.is_table(last("/poll"), "a poll is open")
    -- the plain line the pump painted has stood its 2 s
    now = now + 3
end

---One idle poll reply (the connector's), with `extra` fields.
local function poll_reply(extra)
    local body = { kind = "idle", agent_seen_s = 0 }
    for k, v in pairs(extra or {}) do
        body[k] = v
    end
    reply(last("/poll"), 200, body)
end

local function line()
    return AgentLink.thinking_text("player2")
end

local function count(list, text)
    local n = 0
    for _, s in ipairs(list) do
        if s == text then
            n = n + 1
        end
    end
    return n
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
    AgentLink.plan_told = {}
    now = 1000
    stub(AgentLink, "_narr_clock", function()
        return now
    end)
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
    AgentLink.plan_told = {}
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

describe("S283 -- the table narrates what the agent is doing", function()
    it("N1. the words live in one table, one line per key", function()
        local want = {
            decks = "is studying both decks",
            lessons = "is checking its notes from earlier games",
            -- (2026-12-24, S293) the plan rework's keys
            setup_write = "is writing its setup plan",
            plan_write = "is writing its game plan",
            plan_read = "is going back to its game plan",
            plan_check = "is checking its game plan",
            plan_amend = "is changing its game plan",
            board = "is reading the board",
            attack = "is weighing an attack",
            threats = "is checking what you can do to it",
            distances = "is measuring distances",
            husks = "is looking at the husks",
            card = "is reading a card",
            rules = "is checking the rules",
            move = "is making its move",
        }
        assert.are.same(want, AgentLink.NARRATION)
    end)

    it("N2. with no activity the line is exactly as before, and the pump paints it", function()
        waiting_blue()
        poll_reply()
        assert.are.equal("Blue (Agent) is thinking... 0:12", line())
        assert.are.equal("Blue (Agent) is thinking... 0:12", attrs["enginePromptText.text"])
        assert.are.equal("Blue (Agent) is thinking... 0:12", UI_Decision.bot_thinking_text("player2"))
        assert.are.equal(0, count(said, "Blue (Agent) has its game plan."))
        assert.is_nil(AgentLink.activity)
    end)

    it("N3. each key reads its words, with the clock counting the whole wait", function()
        waiting_blue()
        for key, words in pairs(AgentLink.NARRATION) do
            now = now + 3
            poll_reply({ activity = { key = key, age_s = 0 } })
            assert.are.equal("Blue (Agent) " .. words .. "... 0:12", line(), key)
        end
        wait_s(5)
        now = now + 3
        poll_reply({ activity = { key = "attack", age_s = 0 } })
        AgentLink.pump()
        assert.are.equal("Blue (Agent) is weighing an attack... 0:17", attrs["enginePromptText.text"])
        assert.are.equal("Blue (Agent) is weighing an attack... 0:17", UI_Decision.bot_thinking_text("player2"))
    end)

    it("N4. an activity is fresh for 12 s from when it was set: its age plus the time since the reply", function()
        waiting_blue()
        poll_reply({ activity = { key = "board", age_s = 0 } })
        assert.are.equal("Blue (Agent) is reading the board... 0:12", line())
        now = now + 11
        assert.are.equal("Blue (Agent) is reading the board... 0:12", line(), "11 s old")
        now = now + 1
        assert.are.equal("Blue (Agent) is thinking... 0:12", line(), "exactly 12 s old: stale")
        -- an activity already 5 s old when the reply came is stale 7 s later
        now = now + 10
        line()
        now = now + 3
        poll_reply({ activity = { key = "husks", age_s = 5 } })
        assert.are.equal("Blue (Agent) is looking at the husks... 0:12", line())
        now = now + 6.9
        assert.are.equal("Blue (Agent) is looking at the husks... 0:12", line())
        now = now + 0.2
        assert.are.equal("Blue (Agent) is thinking... 0:12", line(), "5 + 7.1 s old")
    end)

    it("N4b. a negative age counts as 0", function()
        waiting_blue()
        poll_reply({ activity = { key = "board", age_s = -5 } })
        assert.are.equal("Blue (Agent) is reading the board... 0:12", line())
        now = now + 12.5
        assert.are.equal("Blue (Agent) is thinking... 0:12", line(), "12.5 s since the reply: stale")
    end)

    it("N4c. 'is writing its game plan' stays until another key, plan_done or 90 s", function()
        waiting_blue()
        poll_reply({ activity = { key = "plan_write", age_s = 0 } })
        assert.are.equal("Blue (Agent) is writing its game plan... 0:12", line())
        now = now + 30
        assert.are.equal("Blue (Agent) is writing its game plan... 0:12", line(), "30 s: still writing")
        now = now + 59.5
        assert.are.equal("Blue (Agent) is writing its game plan... 0:12", line(), "89.5 s")
        now = now + 0.5
        assert.are.equal("Blue (Agent) is thinking... 0:12", line(), "90 s: given up")
        -- plan_done ends it (after the line's 2 s)
        now = now + 3
        poll_reply({ activity = { key = "plan_write", age_s = 0 } })
        assert.are.equal("Blue (Agent) is writing its game plan... 0:12", line())
        now = now + 20
        poll_reply({ plan_done = true })
        assert.are.equal("Blue (Agent) is thinking... 0:12", line(), "the plan is written")
        -- another key replaces it
        now = now + 3
        poll_reply({ activity = { key = "plan_write", age_s = 0 } })
        line()
        now = now + 20
        poll_reply({ activity = { key = "board", age_s = 0 } })
        assert.are.equal("Blue (Agent) is reading the board... 0:12", line())
    end)

    it("N5. a line stays at least 2 s; only the latest of the waiting ones follows", function()
        waiting_blue()
        poll_reply({ activity = { key = "board", age_s = 0 } })
        assert.are.equal("Blue (Agent) is reading the board... 0:12", line())
        now = now + 0.5
        poll_reply({ activity = { key = "attack", age_s = 0 } })
        assert.are.equal("Blue (Agent) is reading the board... 0:12", line(), "0.5 s: kept")
        now = now + 0.5
        poll_reply({ activity = { key = "threats", age_s = 0 } })
        now = now + 0.9
        assert.are.equal("Blue (Agent) is reading the board... 0:12", line(), "1.9 s: kept")
        now = now + 0.1
        assert.are.equal("Blue (Agent) is checking what you can do to it... 0:12", line(), "2 s: the latest")
        -- the plain line is a line too: shown, it stays 2 s before a new activity replaces it
        now = now + 15
        assert.are.equal("Blue (Agent) is thinking... 0:12", line())
        now = now + 1
        poll_reply({ activity = { key = "move", age_s = 0 } })
        assert.are.equal("Blue (Agent) is thinking... 0:12", line(), "the plain line shown 1 s ago")
        now = now + 1
        assert.are.equal("Blue (Agent) is making its move... 0:12", line())
    end)

    it("N6. an unknown key, or an activity that is not one, reads the plain line", function()
        waiting_blue()
        poll_reply({ activity = { key = "frobnicate", age_s = 0 } })
        assert.are.equal("Blue (Agent) is thinking... 0:12", line())
        for _, bad in ipairs({ "attack", { key = "attack" }, { age_s = 0 }, { key = 5, age_s = 0 } }) do
            now = now + 3
            poll_reply({ activity = bad })
            assert.are.equal("Blue (Agent) is thinking... 0:12", line())
        end
    end)

    it("N6b. an unknown key is the plain line itself: it does not hold back the next known one", function()
        waiting_blue()
        assert.are.equal("Blue (Agent) is thinking... 0:12", line(), "the plain line, standing since long")
        poll_reply({ activity = { key = "frobnicate", age_s = 0 } })
        assert.are.equal("Blue (Agent) is thinking... 0:12", line())
        now = now + 0.5
        poll_reply({ activity = { key = "board", age_s = 0 } })
        assert.are.equal("Blue (Agent) is reading the board... 0:12", line())
    end)

    it("N7. the not-paired, lost, stuck and game-over lines keep their priority", function()
        waiting_blue()
        poll_reply({ activity = { key = "attack", age_s = 0 } })
        assert.are.equal("Blue (Agent) is weighing an attack... 0:12", line(), "precondition")
        AgentLink.state = "lost"
        assert.are.equal("Blue (Agent): the agent bridge is not answering (0:12)", line())
        AgentLink.state = "paired"
        wait_s(78)
        now = now + 1
        poll_reply({ activity = { key = "attack", age_s = 0 } })
        assert.are.equal("Blue (Agent): no answer for 1:30", line())
        AgentLink.state = "unpaired"
        assert.are.equal("Blue (Agent): waiting for pairing", line())
        AgentLink.state = "paired"
        State.game_result = { winner = "player1", reason = "test" }
        assert.is_nil(line())
        State.game_result = nil
    end)

    it("N8. plan_done prints one chat line, once a game, and not again after a reload", function()
        waiting_blue()
        poll_reply({ plan_done = true })
        assert.are.equal(1, count(said, "Blue (Agent) has its game plan."), table.concat(said, " | "))
        poll_reply({ plan_done = true })
        assert.are.equal(1, count(said, "Blue (Agent) has its game plan."), "once")
        -- the in-VM reload path (Bot.after_load: AgentLink.after_load) keeps the game id and the memory
        local gid = AgentLink.game_id
        AgentLink.after_load({ game_id = gid })
        AgentLink._on_plan_done()
        assert.are.equal(1, count(said, "Blue (Agent) has its game plan."), "not after a reload")
        -- another game may say it
        AgentLink.game_id = "otherGame01"
        AgentLink._on_plan_done()
        assert.are.equal(2, count(said, "Blue (Agent) has its game plan."))
    end)

    it("N8b. only plan_done = true counts, and the line names the agent seat's colour", function()
        waiting_blue()
        State.players.player2.color = "Green"
        poll_reply({ plan_done = "yes" })
        assert.are.equal(0, count(said, "Green (Agent) has its game plan."), "a string is not true")
        poll_reply({ plan_done = true })
        assert.are.equal(1, count(said, "Green (Agent) has its game plan."), table.concat(said, " | "))
    end)

    it("N9. an answer reply carries the activity too (also a copy the mod drops)", function()
        waiting_blue()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            seq = 1,
            code = "1",
            activity = { key = "move", age_s = 0 },
        })
        assert.are.equal("move", AgentLink.activity.key)
        -- the connector's re-send of the same answer (a copy the mod drops) still carries the activity
        reply(last("/poll"), 200, {
            kind = "answer",
            id = st.id,
            gen = st.gen,
            seq = 1,
            code = "1",
            activity = { key = "board", age_s = 0 },
        })
        assert.are.equal("board", AgentLink.activity.key)
    end)

    it("N10. a link dropped forgets the activity", function()
        waiting_blue()
        poll_reply({ activity = { key = "attack", age_s = 0 } })
        AgentLink.reset()
        assert.is_nil(AgentLink.activity)
    end)
end)
