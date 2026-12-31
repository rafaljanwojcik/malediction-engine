-- S293 (2026-12-24): the game plan rework's narration (spec 2.8). Two plans: the SETUP PLAN, written at the table's
-- planning step before placement, and the GAME PLAN, written at the agent's first deploy decision; a round check from
-- round 2 on. The thinking line reads verb first, never "is thinking" inside another sentence:
--   the planning step   "Blue (Agent) is preparing its setup plan, please wait" over "writing its setup plan... 0:12"
--   the game plan       "Blue (Agent) is writing its game plan... 0:20"
--   the round check     "Blue (Agent) is checking its game plan... 0:05"
--   an amend            "Blue (Agent) is changing its game plan... 0:03"
-- and two chat lines, each once a game: "Blue (Agent) has its setup plan." (plan_done with plan_stage "setup") and
-- "Blue (Agent) has its game plan." (plan_stage "game"). Protocol both ways: a plan_done with no plan_stage (an older
-- connector) still ends the step and reads the old line "has its game plan."; an older mod ignores plan_stage. The
-- connector's half is scripts/agent_bridge/tests/test_narration.py. The harness is s285's and s283's.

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

local TOKEN = "tok_S293_secret_0123456789abcdef"
local HEADING = "Blue (Agent) is preparing its setup plan, please wait"
local SETUP_LINE = "Blue (Agent) has its setup plan."
local GAME_LINE = "Blue (Agent) has its game plan."
local ROLL = "setup_bid_tiebreak_roll"
local RAIDER = "Boneclaw Raider"

local saved = {}
local said
local attrs
local web
local now

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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

local function pair_from_menu(hello)
    stub(Setup, "start_standard", function() end)
    _G.setupVsAgent({ color = "Red" })
    _G.onAgentCodeChanged(nil, "123456")
    _G.onAgentPair(nil)
    reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
    local body = { ok = true, agent = "connected", resumed = false }
    for k, v in pairs(hello or {}) do
        body[k] = v
    end
    reply(last("/hello"), 200, body)
    Bot.stop()
    State.set_bot_driving(true)
end

local function decks()
    State.current_phase = "setup"
    State.round = 1
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].deck = { RAIDER, RAIDER, RAIDER }
    end
end

---The game started with the plan on: the planning step is up and sent to the agent, a poll open.
local function planning()
    pair_from_menu({ game_plan = true })
    decks()
    Phases.start_game()
    tick()
    local d = last("/decision")
    if d then
        reply(d, 200, { ok = true })
    end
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

---Blue's action menu up in round 2 (an agent decision in play), the line counting 12 s, a poll open.
local function waiting_blue()
    pair_from_menu({ game_plan = true })
    State.current_phase = "action"
    State.round = 2
    card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.active_player = "player2"
    State.initiative = "player2"
    Engagement.update()
    local res = Actions.begin_activation("T")
    assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
    Phases._prompt_action()
    tick()
    local d = last("/decision")
    if d then
        reply(d, 200, { ok = true })
    end
    wait_s(12)
    assert.is_table(last("/poll"), "a poll is open")
    now = now + 3
end

local function poll_reply(extra)
    local body = { kind = "idle", agent_seen_s = 0 }
    for k, v in pairs(extra or {}) do
        body[k] = v
    end
    reply(last("/poll"), 200, body)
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

---The chat lines about the plans (the pairing line and others left out).
local function plan_lines()
    local out = {}
    for _, s in ipairs(said) do
        if s:find(" plan.", 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

local function line()
    return AgentLink.thinking_text("player2")
end

local function placement_entered()
    return State.placement and State.placement._activated == true
end

local function reset_memory()
    AgentLink.plan_told = {}
    AgentLink.game_plan_told = {}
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
    State._decision_auto_resolver = nil
    Bot._remote_reset()
    Bot._levels = {}
    Bot.vs_bot = false
    State.bot_players = {}
    State.remote_players = {}
    install_web()
    AgentLink.reset()
    AgentLink._parked = {}
    reset_memory()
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
    reset_memory()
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
    State.hot_seat = true
    _tts_mock.restore()
end)

describe("S293 -- the two plans' narration", function()
    it("W1. the new keys and their words, verb first; the old keys unchanged", function()
        assert.are.equal("is writing its setup plan", AgentLink.NARRATION.setup_write)
        assert.are.equal("is checking its game plan", AgentLink.NARRATION.plan_check)
        assert.are.equal("is changing its game plan", AgentLink.NARRATION.plan_amend)
        assert.are.equal("is writing its game plan", AgentLink.NARRATION.plan_write)
        assert.are.equal("is going back to its game plan", AgentLink.NARRATION.plan_read)
        for key, words in pairs(AgentLink.NARRATION) do
            assert.are.equal("is ", words:sub(1, 3), key .. ": the words start with the verb 'is'")
            assert.is_nil(words:find("thinking", 1, true), key)
        end
    end)

    it("W2. the planning step: the setup heading in one sentence, the line under it without 'is'", function()
        planning()
        assert.is_false(placement_entered(), "the terrain prompt waits for the setup plan")
        assert.are.equal("agent_plan", State.pending_decision and State.pending_decision.type)
        AgentLink.pump()
        assert.are.equal(HEADING, AgentLink.planning_heading("player2"))
        assert.are.equal(HEADING, attrs["engineHintText.text"])
        assert.are.equal(HEADING .. "\nthinking... 0:00", line())
        wait_s(6)
        now = now + 3
        poll_reply({ activity = { key = "setup_write", age_s = 0 } })
        assert.are.equal(HEADING .. "\nwriting its setup plan... 0:06", line())
        assert.is_nil(tostring(attrs["engineHintText.text"]):find("terrain", 1, true), "never names the terrain")
    end)

    it("W3. 'writing its setup plan' is sticky like the game plan's: still up at 60 s, gone at 90 s", function()
        planning()
        now = now + 3
        poll_reply({ activity = { key = "setup_write", age_s = 0 } })
        now = now + 60
        assert.are.equal(HEADING .. "\nwriting its setup plan... 0:00", line())
        now = now + 30
        assert.are.equal(HEADING .. "\nthinking... 0:00", line())
    end)

    it("W4. plan_done with plan_stage 'setup': the step ends, placement starts, one setup line", function()
        planning()
        now = now + 3
        poll_reply({ activity = { key = "setup_write", age_s = 0 } })
        now = now + 5
        poll_reply({ plan_done = true, plan_stage = "setup" })
        assert.is_false(AgentLink.planning_open())
        assert.is_true(placement_entered(), "placement (the terrain-order roll) follows")
        assert.are.equal(ROLL, State.pending_decision and State.pending_decision.type)
        assert.are.equal(1, count(said, SETUP_LINE), table.concat(said, " | "))
        assert.are.equal(0, count(said, GAME_LINE), "the game plan is not written yet")
        assert.is_nil(AgentLink.activity, "'writing its setup plan' ends")
        -- said again (a lost reply's repeat): nothing more
        poll_reply({ plan_done = true, plan_stage = "setup" })
        assert.are.equal(1, count(said, SETUP_LINE))
    end)

    it("W5. an older connector: plan_done with no plan_stage still ends the step, with the old line", function()
        planning()
        poll_reply({ plan_done = true })
        assert.is_false(AgentLink.planning_open())
        assert.is_true(placement_entered())
        assert.are.equal(1, count(said, GAME_LINE), table.concat(said, " | "))
        assert.are.equal(0, count(said, SETUP_LINE))
    end)

    it("W6. plan_stage 'game': the second line, once a game; 'writing its game plan' ends", function()
        waiting_blue()
        poll_reply({ activity = { key = "plan_write", age_s = 0 } })
        assert.are.equal("Blue (Agent) is writing its game plan... 0:12", line())
        now = now + 20
        poll_reply({ plan_stage = "game" })
        assert.are.equal(1, count(said, GAME_LINE), table.concat(said, " | "))
        assert.are.equal(0, count(said, SETUP_LINE))
        assert.are.equal("Blue (Agent) is thinking... 0:12", line(), "the game plan is written")
        poll_reply({ plan_stage = "game" })
        assert.are.equal(1, count(said, GAME_LINE), "once a game")
        -- the in-VM reload keeps the memory; another game may say it
        AgentLink.after_load({ game_id = AgentLink.game_id })
        AgentLink._on_game_plan()
        assert.are.equal(1, count(said, GAME_LINE), "not after a reload")
        AgentLink.game_id = "otherGame02"
        AgentLink._on_game_plan()
        assert.are.equal(2, count(said, GAME_LINE))
    end)

    it("W7. both lines in one game: the setup line, then the game line, each once", function()
        planning()
        poll_reply({ plan_done = true, plan_stage = "setup" })
        poll_reply({ plan_stage = "game" })
        poll_reply({ plan_done = true, plan_stage = "setup" })
        poll_reply({ plan_stage = "game" })
        assert.are.same({ SETUP_LINE, GAME_LINE }, plan_lines())
    end)

    it("W8. plan_stage alone never ends the planning step; other values are ignored", function()
        planning()
        poll_reply({ plan_stage = "game" })
        assert.is_true(AgentLink.planning_open(), "only plan_done ends the step")
        for _, bad in ipairs({ "Game", "combos", 5, true }) do
            poll_reply({ plan_stage = bad })
        end
        assert.are.same({ GAME_LINE }, plan_lines())
    end)

    it("W9. the round check and an amend read their words, fresh 12 s (not sticky)", function()
        waiting_blue()
        poll_reply({ activity = { key = "plan_check", age_s = 0 } })
        assert.are.equal("Blue (Agent) is checking its game plan... 0:12", line())
        now = now + 3
        poll_reply({ activity = { key = "plan_amend", age_s = 0 } })
        assert.are.equal("Blue (Agent) is changing its game plan... 0:12", line())
        now = now + 12
        assert.are.equal("Blue (Agent) is thinking... 0:12", line())
    end)

    -- AMENDED S413: the popup comes during the step only with the link lost (spec/s413_plan_wait_spec.lua)
    it("W10. the 90 s popup during the step names the setup plan", function()
        planning()
        AgentLink.state = "lost" -- AMENDED S413
        wait_s(90)
        assert.are.equal(
            "Blue (Agent) is still preparing its setup plan (1:30). Switch Blue to Normal, so the bot finishes the "
                .. "game automatically? Or go to the agent's chat and ask it to continue.",
            attrs["engineAgentStuckText.text"]
        )
    end)

    it("W11. the query ops take rule_facts (a plan rule's facts at a landing)", function()
        assert.is_true(AgentLink.QUERY_OPS.rule_facts)
        assert.is_true(AgentLink.QUERY_OPS.check_move, "the others stay")
    end)
end)
