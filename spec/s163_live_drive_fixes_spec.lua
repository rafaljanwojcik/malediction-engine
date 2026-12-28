-- S163: the five defects the session owner's first LIVE drive of the agent seat showed on screen (scratchpad
-- live_drive_1.md, docs/progress/phase_4f.md "Live drive 1"), each reproduced on the path the mod takes (the remote
-- seat, lua/agent_link.lua, lua/ui.lua's HUD), never the console's.
--
--   L1  the thinking line: never on Red's turn, cleared when Blue stops being an agent seat (switch, game over)
--   L2  the seat badge reads "P2 Blue (Agent)" while Blue is remote, "(Bot)" after the switch
--   L3  the deck-end alarm (AB.race_deck_end): not in setup, not for a level shared Refresh (a draw)
--   L4  Blue's second terrain prompt lists the first piece (TERRAIN PLACED SO FAR), through the remote path
--   L5  a remote seat's terrain-order d20: auto-rolled, in chat, and in the agent's event stream
--   H   the HUD hint line names the agent placing, not an instruction to the human
--
-- UI.setAttribute is asynchronous in TTS and UI.getAttribute reads the XML's declared value: every assertion here
-- reads the text the module computes or the setAttribute calls the stub records (`attrs`, last write wins).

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
local TOKEN = "tok_S163_secret_0123456789abcdef"

local saved = {}
local said
local attrs
local web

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
    return id
end

-- The scripted WebRequest (s156's): every request recorded, open until the example replies.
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

local function all(route)
    local out = {}
    for _, r in ipairs(web.reqs) do
        if r.route == route then
            out[#out + 1] = r
        end
    end
    return out
end

local function reply(r, code, body)
    assert(r, "no such request")
    r.done = true
    local text = type(body) == "table" and AgentView.json(body) or body
    r.cb({ is_done = true, is_error = code >= 400, response_code = code, text = text or "" })
end

local function tick(n)
    local w = nil
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        w = Bot.tick()
    end
    return w
end

local function wait_s(s)
    tick(math.floor(s / Bot.TICK_SECONDS))
    AgentLink.pump()
end

local function said_has(needle)
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            return s
        end
    end
    return nil
end

---The menu path: Hard -> the code -> Pair -> /pair 200 -> /hello 200. The loop parked: ticks by hand.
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

---Blue's REAL action menu, raised by the engine.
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
    return d
end

---A placement stage whose turn is `turn` (1 Red, 2 Blue), drops open, Blue's rows a decision-free carry.
local function placement(turn, stage)
    stub(Placement, "drops_open", function()
        return true
    end)
    State.current_phase = "setup"
    State.placement = State.placement or {}
    State.placement.stage = stage or "terrain_1"
    State.placement.turn = turn
    State.placement._activated = true
    State.placement.pending_drop = nil
end

local function blue_rows()
    Bot.set_remote_options(function()
        return { { label = "skip terrain", deliver = function() end } }
    end)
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
    State.game_result = nil
    State.placement = nil
    _tts_mock.restore()
end)

-- =========================================================================
-- L1. The thinking line
-- =========================================================================

describe("S163 L1 -- the thinking line", function()
    it("L1a. on Red's placement turn after Blue's, the pump never paints Blue's line over Red's banner", function()
        pair_from_menu()
        placement(2)
        blue_rows()
        tick()
        wait_s(12)
        assert.are.equal("Blue (Agent) is thinking... 0:12", attrs["enginePromptText.text"], "precondition")
        -- Blue's turn is over (the carry landed): Red's turn, Red's banner on screen
        placement(1)
        UI_Decision._show_placement_stage_banner()
        local red_banner = attrs["enginePromptText.text"]
        assert.truthy(red_banner:find("Place a terrain piece", 1, true), red_banner)
        for _ = 1, 3 do
            AgentLink.pump()
        end
        -- catches: Bot.remote_wait_s kept the finished decision-free item "live" (12 s) and the pump painted
        -- "Blue (Agent) is thinking... 0:12" beside the P1 Red badge (live capture sd_10)
        assert.are.equal(0, Bot.remote_wait_s())
        assert.are.equal(red_banner, attrs["enginePromptText.text"])
        assert.are.equal("P1 Red", attrs["enginePromptOwner.text"])
    end)

    it("L1b. Switch to Normal on Blue's decision-free turn: the agent's line is gone at once", function()
        pair_from_menu()
        placement(2)
        blue_rows()
        tick()
        wait_s(12)
        assert.are.equal("Blue (Agent) is thinking... 0:12", attrs["enginePromptText.text"], "precondition")
        _G.onAgentStuckSwitch(nil)
        assert.is_false(State.is_remote("player2"))
        local text = attrs["enginePromptText.text"]
        -- catches: nothing repainted the prompt after the switch (only a pending Blue DECISION was re-shown)
        assert.is_nil(text:find("(Agent)", 1, true), text)
        assert.are.equal("Blue (Bot, Normal) is thinking...", text)
        -- and the pump, still running until the /bye is answered, never brings it back
        AgentLink.pump()
        assert.is_nil(attrs["enginePromptText.text"]:find("(Agent)", 1, true))
        -- the /decision still in flight is answered, then the /bye goes and is answered: the link is disarmed
        reply(last("/decision"), 200, { ok = true })
        reply(last("/bye"), 200, { ok = true })
        -- (owner, 2026-12-28: one pairing per session) the game's link is gone, the token kept
        assert.are.equal("paired", AgentLink.state)
        assert.is_nil(AgentLink.game_id)
        assert.is_nil(attrs["enginePromptText.text"]:find("(Agent)", 1, true))
    end)

    it("L1c. Switch to Normal on Red's turn after a painted Blue line: Red's banner is put back", function()
        pair_from_menu()
        placement(2)
        blue_rows()
        tick()
        wait_s(12)
        -- a line of the agent's on screen while the turn has gone to Red (what the old pump left: sd_10)
        placement(1)
        UI.setAttribute("enginePromptText", "text", "Blue (Agent) is thinking... 0:00")
        AgentLink.painted = "Blue (Agent) is thinking... 0:00"
        _G.onAgentStuckSwitch(nil)
        local text = attrs["enginePromptText.text"]
        assert.truthy(text:find("Place a terrain piece", 1, true), text)
        assert.are.equal("P1 Red", attrs["enginePromptOwner.text"])
    end)

    it("L1d. game over: no thinking line, whatever the seat", function()
        pair_from_menu()
        blue_menu()
        tick()
        wait_s(5)
        assert.are.equal("Blue (Agent) is thinking... 0:05", attrs["enginePromptText.text"], "precondition")
        State.game_result = { winner = "player1", reason = "mastery" }
        -- catches: thinking_text read the clock of a game that is over
        assert.is_nil(AgentLink.thinking_text("player2"))
        attrs["enginePromptText.text"] = "GAME OVER"
        AgentLink.pump()
        assert.are.equal("GAME OVER", attrs["enginePromptText.text"])
    end)

    it("L1e. a Red decision pending: the line is never painted, whatever Blue's clock", function()
        pair_from_menu()
        blue_menu()
        tick()
        wait_s(5)
        State.set_pending_decision({ type = "mulligan", player_key = "player1", context = {} })
        attrs["enginePromptText.text"] = "RED'S PROMPT"
        AgentLink.pump()
        assert.are.equal("RED'S PROMPT", attrs["enginePromptText.text"])
    end)

    it(
        "L1g. the link dropped with the seat no longer remote (a load that is not an agent game): line put back",
        function()
            pair_from_menu()
            blue_menu()
            tick()
            wait_s(5)
            assert.are.equal("Blue (Agent) is thinking... 0:05", attrs["enginePromptText.text"], "precondition")
            -- the load's roster: Blue a plain bot seat; Bot.after_load drops the link (AgentLink.reset -> disarm)
            State.remote_players = {}
            AgentLink.reset()
            assert.are.equal("off", AgentLink.state)
            -- catches: the pump stopped with the agent's line on screen and nothing repainted it
            assert.are.equal("Blue (Bot, Normal) is thinking...", attrs["enginePromptText.text"])
        end
    )

    it("L1f. a 401 keeps the seat an agent seat: the line says it waits for pairing (not cleared)", function()
        pair_from_menu()
        blue_menu()
        tick()
        wait_s(5)
        reply(last("/poll"), 401, { error = "unknown token" })
        AgentLink.pump()
        assert.are.equal("Blue (Agent): waiting for pairing", attrs["enginePromptText.text"])
    end)
end)

-- =========================================================================
-- L2. The seat badge
-- =========================================================================

describe("S163 L2 -- the seat badge", function()
    it("L2. 'P2 Blue (Agent)' while Blue is remote, 'P2 Blue (Bot)' after the switch", function()
        pair_from_menu()
        placement(2)
        blue_rows()
        UI_Decision._show_placement_stage_banner()
        -- catches: the badge took " (Bot)" from State.is_bot alone (capture sd_07)
        assert.are.equal("P2 Blue (Agent)", attrs["enginePromptOwner.text"])
        tick()
        _G.onAgentStuckSwitch(nil)
        assert.are.equal("P2 Blue (Bot)", attrs["enginePromptOwner.text"])
    end)

    it("L2b. a Blue decision on an agent seat: the badge says Agent", function()
        pair_from_menu()
        local d = blue_menu()
        UI_Decision.show(d)
        assert.are.equal("P2 Blue (Agent)", attrs["enginePromptOwner.text"])
    end)
end)

-- =========================================================================
-- H. The hint line while the agent places
-- =========================================================================

describe("S163 H -- the setup hint names the agent", function()
    it("H1. Blue (Agent) placing terrain / a husk; Red's own turn keeps the instruction", function()
        pair_from_menu()
        placement(2)
        UI_Engine.update()
        -- catches: "Drag a terrain piece from your tray ..., or click Skip rest" addressed to the human at Red
        assert.are.equal("Blue (Agent) is placing terrain", attrs["engineHintText.text"])
        placement(2, "husks")
        UI_Engine.update()
        assert.are.equal("Blue (Agent) is placing a husk", attrs["engineHintText.text"])
        placement(1)
        UI_Engine.update()
        assert.truthy(attrs["engineHintText.text"]:find("Drag a terrain piece", 1, true))
    end)
end)

-- =========================================================================
-- L4. The second terrain prompt lists the first piece (remote path)
-- =========================================================================

describe("S163 L4 -- terrain placed so far, through the remote seat", function()
    it("L4. Blue's second placement body: PLACING the next piece, TERRAIN PLACED SO FAR names the first", function()
        pair_from_menu()
        local objs = {}
        for _, g in ipairs({ "blue_a", "blue_b" }) do
            objs[g] = {
                getGUID = function()
                    return g
                end,
                isDestroyed = function()
                    return false
                end,
            }
        end
        stub(_G, "getObjectFromGUID", function(g)
            return objs[g]
        end)
        State.terrain_trays = State.terrain_trays or {}
        State.terrain_trays.player2 = {
            terrain_1 = {
                guid = "blue_a",
                card_name = "Noxious Fleshgardens",
                size = "piece_1",
                size_area = 9,
                index = 1,
            },
            terrain_2 = { guid = "blue_b", card_name = "Deathshroud Mire", size = "piece_2", size_area = 4, index = 2 },
        }
        -- the first piece is down (Placement.confirm_pending's register), Red has placed, Blue's second turn
        Terrain.register_terrain({
            guid = "blue_a",
            card_name = "Noxious Fleshgardens",
            owner = "player2",
            position = { 4, 1, 11 },
            radius = 3,
        })
        placement(2, "terrain_2")
        AgentView.install("player2")
        tick()
        local b = last("/decision")
        assert.is_table(b, "Blue's second placement was posted")
        local info = tostring(b.body.info)
        assert.truthy(info:find("PLACING Deathshroud Mire", 1, true), info)
        assert.truthy(info:find("TERRAIN PLACED SO FAR: Noxious Fleshgardens at (4,11)", 1, true), info)
    end)
end)

-- =========================================================================
-- L5. A remote seat's terrain-order d20
-- =========================================================================

describe("S163 L5 -- the terrain-order roll of a remote seat", function()
    it("L5. auto-rolled (never sent), in chat, and in both seats' event streams", function()
        pair_from_menu()
        State.current_phase = "setup"
        local winner = nil
        Bidding.roll_off("player1", "player2", { label = "TERRAIN ORDER" }, function(w)
            winner = w
        end)
        assert.are.equal("player1", State.pending_decision.player_key, "precondition: Red rolls first")
        UI_Decision.resolve(15)
        local d = State.pending_decision
        assert.truthy(d and d.type == "setup_bid_tiebreak_roll" and d.player_key == "player2", "Blue's roll")
        tick(3)
        -- a die roll is not a choice: never posted to the agent, rolled by the bot's door
        assert.are.equal(0, #all("/decision"))
        assert.are_not.equal(d, State.pending_decision)
        local line = said_has("TERRAIN ORDER — Blue rolled ")
        assert.is_string(line, table.concat(said, "\n"))
        local n = tonumber(line:match("Blue rolled (%d+)"))
        assert.is_number(n)
        -- catches: the roll is QUIET in the journal, so the agent never heard of either roll
        local ev = table.concat(AgentView.journal_events("player2"), "\n")
        assert.truthy(ev:find("player1 (Red) rolled 15 for terrain order", 1, true), ev)
        assert.truthy(ev:find("player2 (Blue) rolled " .. n .. " for terrain order", 1, true), ev)
        local red = table.concat(AgentView.journal_events("player1"), "\n")
        assert.truthy(red:find("player2 (Blue) rolled " .. n, 1, true), red)
        assert.is_true(winner == "player1" or winner == "player2" or n == 15)
    end)
end)

-- =========================================================================
-- L3. The deck-end alarm (the Lua half; core.py's half is tests/test_r14.py)
-- =========================================================================

describe("S163 L3 -- the deck-end alarm", function()
    local function deck_of(n)
        local d = {}
        for i = 1, n do
            d[i] = RAIDER
        end
        return d
    end

    it("L3a. setup, 0-0, both decks 30: no alarm block", function()
        State.current_phase = "setup"
        State.round = 1
        State.players.player1.deck, State.players.player2.deck = deck_of(30), deck_of(30)
        State.players.player1.hand, State.players.player2.hand = {}, {}
        AgentView.C.me = "player2"
        local ck = AgentView.clock("player2")
        assert.are.equal("both", ck.first_short, "precondition: both short together")
        local rc = AgentView.race("player2", {}, {})
        -- catches: `m <= o` read a level 0-0 start as "not ahead" (the live first view's DECK END block)
        assert.is_nil(rc.me.alarm)
        assert.is_nil(rc.me.decided)
        assert.is_nil(rc.me.held)
    end)

    it("L3b. both short, level after scoring: the block, +1 net to be ahead (S166 H1)", function()
        State.current_phase = "action"
        State.round = 6
        State.players.player1.deck, State.players.player2.deck = deck_of(6), deck_of(6)
        State.players.player1.mastery, State.players.player2.mastery = 20, 20
        AgentView.C.me = "player2"
        assert.are.equal("both", AgentView.clock("player2").first_short, "precondition")
        local rc = AgentView.race("player2", {}, {})
        -- AMENDED S166 (round 16, review13d H1, the v30 ten-round 20-20 standoff): level after scoring builds the
        -- block again, marked `level`, "+1 net to be ahead there (+0 to draw)"; L3a (setup, 0-0) stays silent
        assert.is_table(rc.me.alarm)
        assert.is_true(rc.me.alarm.level)
        assert.are.equal(1, rc.me.decided.net)
        -- behind by one: the block, with the net
        State.players.player2.mastery = 19
        local rc2 = AgentView.race("player2", {}, {})
        assert.is_table(rc2.me.alarm)
        assert.are.equal(2, rc2.me.decided.net)
    end)

    it("L3c. short first: the block in every phase but setup, whatever the totals", function()
        State.current_phase = "action"
        State.round = 2
        State.players.player1.deck, State.players.player2.deck = deck_of(20), deck_of(2)
        State.players.player1.mastery, State.players.player2.mastery = 0, 0
        AgentView.C.me = "player2"
        assert.are.equal("me", AgentView.clock("player2").first_short, "precondition")
        assert.is_table(AgentView.race("player2", {}, {}).me.alarm)
        State.current_phase = "setup"
        assert.is_nil(AgentView.race("player2", {}, {}).me.alarm)
    end)
end)
