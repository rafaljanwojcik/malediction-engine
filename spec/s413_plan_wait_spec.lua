-- S413 (2026-12-30): the wait on the agent's planning step. Owner, on a recording: "I wouldn't also display the
-- switch to normal bot screen for it, we want the agent to plan, thats the whole point, we can instead tell user
-- 'agent takes longer than usual, but this is its most costly step to plan before the game, please bear with us'",
-- and "We can offer it as small greyed out button in bottom right corner as a way out".
--
-- During the planning step, with the link paired, the 90 s "Switch to Normal / Keep waiting" popup does not come.
-- At the popup's time a panel under the prompt bar (engineAgentPlanWait) says the patience line and holds a small
-- grey "Switch to Normal" (the popup's own handler, onAgentStuckSwitch). A lost or unpaired link keeps today's
-- popup; every other wait keeps today's popup and timing. The harness is spec/s285_agent_planning_step_spec.lua's.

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

local PATIENCE = "The agent is planning the game. This is its longest step; play starts as soon as it is done."

local function element(xml, id)
    local at = xml:find('id="' .. id .. '"', 1, true)
    assert.is_truthy(at, id)
    local s = xml:sub(1, at):match(".*()<")
    return xml:sub(s, xml:find(">", at, true))
end

local function popup_up()
    return attrs["engineAgentStuck.active"] == "true"
end

local function plan_wait_up()
    return attrs["engineAgentPlanWait.active"] == "true"
end

describe("S413 -- the wait on the planning step: no popup, a patience line and a grey way out", function()
    it("Q1. paired, past 90 s: no popup; the patience panel and its button come instead", function()
        planning()
        wait_s(89)
        assert.is_false(popup_up())
        assert.is_false(plan_wait_up(), "nothing before the popup's time")
        wait_s(1)
        assert.is_false(popup_up(), "the popup never comes during the planning step")
        assert.is_true(plan_wait_up())
        assert.are.equal(PATIENCE, attrs["engineAgentPlanWaitText.text"])
        -- much later still: no popup (Keep waiting's 90 s re-offer does not apply either)
        wait_s(200)
        assert.is_false(popup_up())
        assert.is_true(plan_wait_up())
        assert.is_true(AgentLink.planning_open())
    end)

    it("Q2. the clock keeps running under the heading; no 'no answer for' line while paired", function()
        planning()
        wait_s(95)
        assert.are.equal(HEADING .. "\nthinking... 1:35", AgentLink.thinking_text("player2"))
        assert.are.equal(HEADING .. "\nthinking... 1:35", attrs["enginePromptText.text"])
    end)

    it("Q3. the grey button is the popup's Switch to Normal: same handler; the bot starts the game", function()
        local xml = UI_Engine.get_xml()
        local btn = element(xml, "engineAgentPlanSwitchBtn")
        assert.truthy(btn:find('onClick="onAgentStuckSwitch"', 1, true), btn)
        assert.truthy(btn:find('text="Switch to Normal"', 1, true), btn)
        planning()
        wait_s(90)
        assert.is_true(plan_wait_up())
        _G.onAgentStuckSwitch(nil)
        assert.is_false(plan_wait_up(), "the panel goes with the switch")
        assert.is_false(popup_up())
        tick(3)
        assert.is_false(AgentLink.planning_open())
        assert.is_true(placement_entered(), "the bot did not start the game")
        assert.are.equal(ROLL, pending() and pending().type)
        assert.is_false(State.is_remote("player2"))
    end)

    it("Q4. the panel's XML: in the HUD under the prompt, low-emphasis button at the bottom right", function()
        local xml = UI_Engine.get_xml()
        local panel = element(xml, "engineAgentPlanWait")
        assert.truthy(panel:find('active="false"', 1, true), panel)
        assert.truthy(panel:find('rectAlignment="UpperRight"', 1, true), panel)
        assert.truthy(panel:find('offsetXY="0 -202"', 1, true), panel)
        assert.truthy(element(xml, "engineAgentPlanWaitText"))
        -- the panel sits inside engineHud, after the prompt (it moves with a dragged HUD)
        local hud_open = xml:find('id="engineHud"', 1, true)
        local prompt = xml:find('id="enginePrompt"', 1, true)
        local at = xml:find('id="engineAgentPlanWait"', 1, true)
        assert.is_true(hud_open < prompt and prompt < at)
        local layout = xml:sub(at, xml:find("</Panel>", at, true))
        assert.truthy(layout:find('childAlignment="LowerRight"', 1, true), "the button sits bottom right")
        -- the button is grey, not the popup's gold
        local btn = element(xml, "engineAgentPlanSwitchBtn")
        assert.is_nil(btn:find("#C9A23A", 1, true), "not the popup's gold")
        assert.truthy(btn:find('textColor="#A8A8B0"', 1, true), btn)
        -- the text after the button in the layout? no: the button is the layout's last child (right)
        local text_at = layout:find('id="engineAgentPlanWaitText"', 1, true)
        local btn_at = layout:find('id="engineAgentPlanSwitchBtn"', 1, true)
        assert.is_true(text_at < btn_at)
    end)

    it(
        "Q5. link lost during the step: today's popup, at today's time, with today's words; no patience panel",
        function()
            planning()
            AgentLink.state = "lost"
            wait_s(89)
            assert.is_false(popup_up())
            wait_s(1)
            assert.is_true(popup_up())
            assert.is_false(plan_wait_up())
            assert.are.equal(
                "Blue (Agent) is still preparing its setup plan (1:30). Switch Blue to Normal, so the bot finishes the "
                    .. "game automatically? Or go to the agent's chat and ask it to continue.",
                attrs["engineAgentStuckText.text"]
            )
            assert.are.equal(
                HEADING .. "\nthe agent bridge is not answering (1:30)",
                AgentLink.thinking_text("player2")
            )
            -- the link comes back: the popup goes, the patience panel comes
            AgentLink.state = "paired"
            AgentLink.pump()
            assert.is_false(popup_up())
            assert.is_true(plan_wait_up())
            -- and lost again (past the time): the popup again at once, the panel down
            AgentLink.state = "lost"
            AgentLink.pump()
            assert.is_true(popup_up())
            assert.is_false(plan_wait_up())
        end
    )

    it("Q6. unpaired during the step (the token refused): today's 'not paired' popup", function()
        planning()
        AgentLink._token_refused()
        assert.is_true(AgentLink.planning_open())
        wait_s(90)
        assert.is_true(popup_up())
        assert.truthy(attrs["engineAgentStuckText.text"]:find("The agent is not paired", 1, true))
        assert.is_false(plan_wait_up())
    end)

    it("Q7. plan_done after the panel came: the panel goes at once and the game starts", function()
        planning()
        wait_s(100)
        assert.is_true(plan_wait_up())
        poll_reply({ plan_done = true })
        assert.is_false(plan_wait_up())
        assert.is_true(placement_entered())
    end)

    it("Q8. a dropped link (disarm) takes the panel down", function()
        planning()
        wait_s(90)
        assert.is_true(plan_wait_up())
        AgentLink.disarm()
        assert.is_false(plan_wait_up())
    end)

    it("Q9. every other wait keeps today's popup and timing", function()
        planning()
        poll_reply({ plan_done = true })
        -- the agent's next decision (a mulligan) after the step
        State.pending_decision = nil
        State.set_pending_decision({ type = "mulligan", player_key = "player2", context = { hand = {} } })
        tick()
        wait_s(89)
        assert.is_false(popup_up())
        wait_s(1)
        assert.is_true(popup_up())
        assert.are.equal("It seems the agent got stuck (no answer for ", attrs["engineAgentStuckText.text"]:sub(1, 44))
        assert.is_false(plan_wait_up())
        assert.are.equal("Blue (Agent): no answer for 1:30", AgentLink.thinking_text("player2"))
    end)

    it("Q10. the Blue toggle's confirm still opens during the step", function()
        planning()
        wait_s(90)
        AgentLink.on_toggle()
        assert.is_true(popup_up())
        assert.truthy(attrs["engineAgentStuckText.text"]:find("cannot take the seat back", 1, true))
        -- the pump leaves a confirm alone
        AgentLink.pump()
        assert.is_true(popup_up())
    end)
end)
