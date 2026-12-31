-- S285 (2026-12-23): the agent's planning step (docs/dev/agent_bridge.md "The planning step"). Owner: "The terrain
-- placement prompt should not show up if we're waiting for the agent to write the plan, it should go into agent
-- planning its move immediately. It should also say above a general 'Agent is preparing its game plan, please wait'
-- or something like that, during entire planning phase."
--
-- With the connector's game plan on (its hello's `game_plan = true`), Phases.start_game raises one decision of the
-- agent's seat, `agent_plan`, BEFORE it enters placement (the terrain-order roll): nobody else's prompt comes first.
-- The prompt bar reads two lines, the fixed heading over the narration; the hint line names the step. It ends on
-- plan_done (a poll reply), on the agent's own answer (`plan skip`), or on "Switch to Normal" (the built-in bot
-- answers it); the 90 s popup offers that switch as on any stalled decision. Plan off, an older connector or no
-- pairing: no step, the game starts exactly as before. The connector's half is
-- scripts/agent_bridge/tests/test_planning_step.py. The harness is spec/s283_agent_narration_spec.lua's.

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

local TOKEN = "tok_S285_secret_0123456789abcdef"
-- (2026-12-24, S293) the step is the setup plan's: spec/s293_plan_narration_spec.lua has the new lines
local HEADING = "Blue (Agent) is preparing its setup plan, please wait"
local ROLL = "setup_bid_tiebreak_roll"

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

---The menu's Hard start: pair, then the connector's hello (`hello` extra fields: game_plan, ...).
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

---Both decks loaded (Phases.start_game's guard), round 1 in setup: what Start the Game reaches.
local function decks()
    State.current_phase = "setup"
    State.round = 1
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].deck = { "Boneclaw Raider", "Boneclaw Raider", "Boneclaw Raider" }
    end
end

---The game started with the plan on: the step is up and sent to the agent, a poll open.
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

local function pending()
    return State.pending_decision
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

---A new game's State with the agent seat kept (State.init clears the seats).
local function reinit()
    local rp, bp = State.remote_players, State.bot_players
    State.init()
    State.remote_players, State.bot_players = rp, bp
end

local function placement_entered()
    return State.placement and State.placement._activated == true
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
    State.hot_seat = true
    _tts_mock.restore()
end)

describe("S285 -- the agent's planning step", function()
    it("P1. plan on: the step is the first prompt, the agent's; placement (the terrain-order roll) waits", function()
        planning()
        local d = pending()
        assert.is_table(d)
        assert.are.equal("agent_plan", d.type)
        assert.are.equal("player2", d.player_key)
        assert.is_true(AgentLink.planning_open())
        assert.is_false(placement_entered(), "placement was entered before the plan")
        -- it went to the agent as its decision
        local st = Bot.remote_status()
        assert.are.equal("agent_plan", st.type)
        assert.is_true(st.sent == true)
        -- and nothing of Red's: the queue holds nothing behind it
        assert.are.equal(0, #(State._decision_queue or {}))
    end)

    it("P2. the prompt bar: two lines, the heading over the narration; the hint line names the step", function()
        planning()
        AgentLink.pump()
        assert.are.equal(HEADING .. "\nthinking... 0:00", AgentLink.thinking_text("player2"))
        assert.are.equal(HEADING .. "\nthinking... 0:00", attrs["enginePromptText.text"])
        assert.are.equal(HEADING, attrs["engineHintText.text"])
        -- the narration under the heading, with its clock
        wait_s(6)
        now = now + 3 -- the plain line has stood its 2 s
        poll_reply({ activity = { key = "lessons", age_s = 0 } })
        AgentLink.pump()
        assert.are.equal(HEADING .. "\nchecking its notes from earlier games... 0:06", attrs["enginePromptText.text"])
        now = now + 3
        poll_reply({ activity = { key = "decks", age_s = 0 } })
        assert.are.equal(HEADING .. "\nstudying both decks... 0:06", AgentLink.thinking_text("player2"))
        now = now + 3
        poll_reply({ activity = { key = "plan_write", age_s = 0 } })
        assert.are.equal(HEADING .. "\nwriting its game plan... 0:06", AgentLink.thinking_text("player2"))
        -- never "is placing terrain"
        assert.is_nil(tostring(attrs["engineHintText.text"]):find("placing", 1, true))
        -- the HUD's own repaint of the bot prompt writes the same two lines
        UI_Decision.show(pending())
        assert.are.equal(HEADING .. "\nwriting its game plan... 0:06", attrs["enginePromptText.text"])
        assert.are.equal("P2 Blue (Agent)", attrs["enginePromptOwner.text"])
        assert.are.equal("false", attrs["enginePromptBtn1.active"], "no button for the human")
    end)

    it("P3. the lost-link and no-answer lines stay under the heading", function()
        planning()
        AgentLink.state = "lost"
        wait_s(40)
        assert.are.equal(HEADING .. "\nthe agent bridge is not answering (0:40)", AgentLink.thinking_text("player2"))
        AgentLink.state = "paired"
        wait_s(50)
        -- AMENDED S413: on the planning step of a paired link the clock runs on under the heading ("no answer for" is
        -- the stalled-decision line; spec/s413_plan_wait_spec.lua)
        assert.are.equal(HEADING .. "\nthinking... 1:30", AgentLink.thinking_text("player2")) -- AMENDED S413
        AgentLink.state = "lost" -- AMENDED S413: a lost link keeps its line
        assert.are.equal(HEADING .. "\nthe agent bridge is not answering (1:30)", AgentLink.thinking_text("player2"))
    end)

    it("P4. plan_done ends the step: placement starts, one chat line, the bar back to one line", function()
        planning()
        wait_s(20)
        poll_reply({ plan_done = true })
        assert.is_false(AgentLink.planning_open())
        assert.is_true(placement_entered(), "placement was not entered")
        assert.are.equal(ROLL, pending() and pending().type, "the terrain-order roll is next")
        assert.are.equal(1, count(said, "Blue (Agent) has its game plan."), table.concat(said, " | "))
        -- a second plan_done changes nothing
        local d = pending()
        poll_reply({ plan_done = true })
        assert.are.equal(d, pending())
        assert.are.equal(1, count(said, "Blue (Agent) has its game plan."))
        -- the agent's next decision reads one line again
        State.pending_decision = { type = "mulligan", player_key = "player2", context = {} }
        assert.are.equal("Blue (Agent) is thinking... 0:00", AgentLink.thinking_text("player2"))
    end)

    it("P5. while the step is up the poll says so; after it, it does not", function()
        planning()
        -- the poll open since the hello was sent before the step; the next one says so
        assert.is_nil(last("/poll").body.planning)
        poll_reply()
        assert.is_true(last("/poll").body.planning == true)
        poll_reply({ plan_done = true })
        assert.is_nil(last("/poll").body.planning)
    end)

    it("P6. the agent declines to plan (`plan skip`: it answers the step's one option): the game starts", function()
        planning()
        local st = Bot.remote_status()
        reply(last("/poll"), 200, { kind = "answer", id = st.id, gen = st.gen, seq = 1, code = "1" })
        tick(2)
        assert.is_true(placement_entered(), "the step's answer did not start the game")
        assert.are.equal(ROLL, pending() and pending().type)
        assert.are.equal(0, count(said, "Blue (Agent) has its game plan."), "no plan: no plan line")
    end)

    -- AMENDED S413: the popup no longer comes on the planning step of a paired link (spec/s413_plan_wait_spec.lua);
    -- with the link lost it comes as before, and Keep waiting re-offers it 90 s later
    it("P7. 90 s without plan_done, the link lost: the popup; Keep waiting offers it again 90 s later", function()
        planning()
        AgentLink.state = "lost" -- AMENDED S413
        wait_s(89)
        assert.is_not.equal("true", attrs["engineAgentStuck.active"])
        wait_s(1)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
        AgentLink.keep_waiting()
        assert.are.equal("false", attrs["engineAgentStuck.active"])
        assert.is_true(AgentLink.planning_open(), "Keep waiting keeps the step")
        wait_s(89)
        assert.are.equal("false", attrs["engineAgentStuck.active"])
        wait_s(1)
        assert.are.equal("true", attrs["engineAgentStuck.active"])
    end)

    it("P8. Switch to Normal: the built-in bot answers the step and the game starts", function()
        planning()
        wait_s(90)
        -- AMENDED S413: the way out at 90 s is the patience panel's grey button (the same handler), not the popup
        assert.are.equal("true", attrs["engineAgentPlanWait.active"]) -- AMENDED S413
        _G.onAgentStuckSwitch(nil)
        assert.are.equal("false", attrs["engineAgentPlanWait.active"]) -- AMENDED S413
        tick(3)
        assert.is_false(AgentLink.planning_open())
        assert.is_true(placement_entered(), "the bot did not start the game")
        assert.is_not_nil(pending())
        assert.are.equal(ROLL, pending().type)
    end)

    it("P9. plan off, an older connector (no field) or no pairing: no step, the game starts as before", function()
        for _, hello in ipairs({ { game_plan = false }, {}, { game_plan = "yes" } }) do
            pair_from_menu(hello)
            decks()
            Phases.start_game()
            assert.is_true(placement_entered())
            assert.are.equal(ROLL, pending() and pending().type)
            AgentLink.reset()
            for i = #saved, 1, -1 do
                saved[i].tbl[saved[i].key] = saved[i].val
            end
            saved = {}
            State.init()
            stub(_G, "printToAll", function(msg)
                table.insert(said, tostring(msg))
            end)
            stub(_G.UI, "setAttribute", function(id, attr, value)
                attrs[id .. "." .. attr] = value
            end)
            stub(AgentLink, "_narr_clock", function()
                return now
            end)
            install_web()
        end
        -- not paired at all (a plain vs-Bot game, the link off)
        decks()
        Phases.start_game()
        assert.is_true(placement_entered())
        assert.is_false(AgentLink.planning_open())
    end)

    it("P10. no step when this game's plan was already told stored, or the seat is not the agent's", function()
        pair_from_menu({ game_plan = true })
        decks()
        AgentLink.plan_told[AgentLink.game_id] = true
        Phases.start_game()
        assert.is_true(placement_entered())
        assert.is_false(AgentLink.planning_open())
        -- the seat handed to the bot (Switch to Normal earlier): no step
        State.init()
        AgentLink.plan_told = {}
        decks()
        State.remote_players = {}
        Phases.start_game()
        assert.is_true(placement_entered())
    end)

    it("P11. through Start the Game: setup_ready's Start raises the step, not the roll", function()
        pair_from_menu({ game_plan = true })
        decks()
        stub(Setup, "populate_decks_from_table", function() end)
        State.set_pending_decision({
            type = "setup_ready",
            player_key = "player1",
            context = {},
            callback = function()
                Setup.commit_start_game()
            end,
        })
        State.resolve_decision("start_game")
        assert.are.equal("agent_plan", pending() and pending().type)
        assert.is_false(placement_entered())
    end)

    it("P12. a reload during the step: nothing of it is saved; Start re-raises it only once paired again", function()
        planning()
        assert.are.equal("C", Flow.CLASS.agent_plan, "setup class: the setup_ready rehydrate owns a reload")
        -- the reload: the decision is gone (never serialized), the link unpaired (Bot.after_load)
        local gid = AgentLink.game_id
        State.pending_decision = nil
        AgentLink.after_load({ game_id = gid })
        assert.is_false(AgentLink.plan_on)
        -- Start pressed before pairing again: no step, the game starts (the agent plans at its first decision)
        Phases.start_game()
        assert.is_true(placement_entered())
        assert.is_false(AgentLink.planning_open())
    end)

    it("P12b. a reload, paired again before Start: the step is raised again", function()
        planning()
        local gid = AgentLink.game_id
        State.pending_decision = nil
        AgentLink.after_load({ game_id = gid })
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, game_plan = true })
        Phases.start_game()
        assert.is_true(AgentLink.planning_open())
        assert.is_false(placement_entered())
    end)

    it("P13. online (two humans seated): the two lines are visible to every seat", function()
        planning()
        State.hot_seat = false
        UI_Decision.show(pending())
        assert.are.equal("", attrs["enginePrompt.visibility"])
        assert.are.equal(HEADING .. "\nthinking... 0:00", attrs["enginePromptText.text"])
    end)

    it("P14. a plan_done with no step up does nothing; a dropped link leaves the step up", function()
        pair_from_menu({ game_plan = true })
        decks()
        AgentLink._end_planning()
        assert.is_nil(pending())
        assert.is_false(placement_entered())
        Phases.start_game()
        assert.is_true(AgentLink.planning_open())
        AgentLink.disarm()
        assert.is_true(AgentLink.planning_open(), "a dropped link leaves the step (the popup offers the switch)")
        assert.is_false(placement_entered())
    end)

    it(
        "P15. no step when the link is not paired or its hello is not done (each on its own), or after a refusal",
        function()
            -- the hello not done (a re-hello under way), all else as for a step
            pair_from_menu({ game_plan = true })
            decks()
            AgentLink.hello_done = false
            Phases.start_game()
            assert.is_false(AgentLink.planning_open(), "the hello is not done")
            assert.is_true(placement_entered())
            -- not paired (the state says so), the hello done and the plan on
            reinit()
            decks()
            AgentLink.hello_done = true
            AgentLink.state = "unpaired"
            assert.is_true(AgentLink.plan_on)
            Phases.start_game()
            assert.is_true(State.is_remote("player2"), "the seat is still the agent's")
            assert.is_false(AgentLink.planning_open(), "not paired")
            -- the bridge refused the token: the switch is forgotten with it
            reinit()
            decks()
            AgentLink.state = "paired"
            AgentLink.hello_done = true
            AgentLink._token_refused()
            assert.is_false(AgentLink.plan_on)
            Phases.start_game()
            assert.is_false(AgentLink.planning_open(), "after a refusal")
        end
    )

    it(
        "P16. re-paired with a connector whose plan is off while the step is up: the step ends, the game starts",
        function()
            planning()
            AgentLink._token_refused()
            assert.is_true(AgentLink.planning_open(), "unpaired: the step waits (the popup offers the switch)")
            _G.onAgentCodeChanged(nil, "654321")
            _G.onAgentPair(nil)
            reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
            reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true })
            assert.is_false(AgentLink.planning_open())
            assert.is_true(placement_entered())
            assert.are.equal(0, count(said, "Blue (Agent) has its game plan."))
        end
    )

    it("P16b. re-paired with the plan still on: the step stays up", function()
        planning()
        AgentLink._token_refused()
        _G.onAgentCodeChanged(nil, "654321")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 2 })
        reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = true, game_plan = true })
        assert.is_true(AgentLink.planning_open())
        assert.is_false(placement_entered())
    end)

    -- AMENDED S413: the popup comes during the step only with the link lost (spec/s413_plan_wait_spec.lua)
    it("P17. the 90 s popup during the step has its own words; on another decision it reads as before", function()
        planning()
        AgentLink.state = "lost" -- AMENDED S413
        wait_s(90)
        assert.are.equal(
            "Blue (Agent) is still preparing its setup plan (1:30). Switch Blue to Normal, so the bot finishes the "
                .. "game automatically? Or go to the agent's chat and ask it to continue.",
            attrs["engineAgentStuckText.text"]
        )
        State.pending_decision = { type = "mulligan", player_key = "player2", context = {} }
        local other = AgentLink.popup_text("stuck")
        assert.are.equal("It seems the agent got stuck (no answer for ", other:sub(1, 44))
    end)

    it("P18. SETUP READY names the planning step only when Start will raise it", function()
        local function setup_ready_text()
            UI_Decision.show({ type = "setup_ready", player_key = "player1", context = {} })
            return attrs["enginePromptText.text"]
        end
        local plain = "SETUP READY — Decks loaded. Start the Game (this HUD button) rolls for terrain order, then "
            .. "terrain and husk placement. Mulligan and the setup bid come after."
        assert.are.equal(plain, setup_ready_text(), "no link")
        pair_from_menu({ game_plan = true })
        assert.are.equal(
            "SETUP READY — Decks loaded. Start the Game: Blue (Agent) prepares its setup plan first, then you roll "
                .. "for terrain order.",
            setup_ready_text()
        )
        AgentLink.plan_on = false
        assert.are.equal(plain, setup_ready_text(), "the plan off")
    end)

    it("P19. the turn strip follows the step's seat (Blue), as for the mulligan", function()
        planning()
        assert.is_true(UI_Engine.TURN_OWNER_TYPES.agent_plan)
        assert.are.equal("player2", UI_Engine.turn_strip_seat())
    end)

    it("P20. after Switch to Normal the hint line no longer names the agent's planning", function()
        planning()
        wait_s(90)
        _G.onAgentStuckSwitch(nil)
        -- the decision as it stands before the bot's next tick answers it
        State.pending_decision = { type = "agent_plan", player_key = "player2", context = {} }
        UI_Engine.update()
        assert.is_not.equal(HEADING, attrs["engineHintText.text"])
    end)

    it("P21. the step's answer makes no line in the agent's journal", function()
        planning()
        AgentView.journal_ensure()
        local n = #AgentView.J.lines
        AgentView.on_decision({ type = "agent_plan", player_key = "player2", context = {} }, "start")
        assert.are.equal(n, #AgentView.J.lines)
    end)
end)
