-- S174 (live drive 3, LD3-5): a mid-game reload of an AGENT game, the whole save path headless.
--
-- Live: a captured onSave() (41 KB, with bot_remote, no "Bearer") fed to onLoad by a Global-script reload shim came
-- back at the MAIN MENU, "Rules engine: OFF", round 1, no units, AgentLink "off". The question: does onLoad(saved)
-- restore an agent game -- the engine switch, its state, the remote seat, the link `unpaired`, the pairing panel --
-- and after a re-pair is the waiting decision sent again?
--
-- Here the save is the COMBINED one, made as the build makes it: the official mod's own Global (the author's script,
-- mod_extracts/global_script.lua) under EngineMode.author_env, EngineMode.install() over the engine's onLoad / onSave,
-- so onSave() is EngineMode.on_save ({"engine_mode": {"enabled": true}, "author": "<the author's save>", "engine":
-- "<the engine's save>"}) and onLoad(s) is EngineMode.on_load. JSON is a REAL encoder / decoder (the bot_match
-- harness's), so the text that is saved is the text that is read. The reload is a fresh VM as far as the save can
-- tell: the engine switch back to its default (off), State.init, the link reset, the remote seat's session gone.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
require("agent_view")
require("agent_link")

local RAIDER = "Boneclaw Raider"
local TOKEN = "tok_S174_secret_0123456789abcdef"
local PRISTINE_EVENTS = Events.snapshot()

local saved = {}
local web, attrs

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
        custom = function(url, method, _download, data, headers, cb)
            local r = {
                url = url,
                method = method,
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
    r.done = true
    r.cb({
        is_done = true,
        is_error = code >= 400,
        response_code = code,
        text = type(body) == "table" and AgentView.json(body) or body,
    })
end

local function tick(n)
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        Bot.tick()
    end
end

---The build's Global: the author's script beside the engine, EngineMode's dispatchers on onLoad / onSave.
local function install_build()
    _G.EngineMode = nil
    dofile("lua/engine_mode.lua")
    local f = assert(io.open("mod_extracts/global_script.lua", "rb"))
    local author_text = f:read("*a")
    f:close()
    local main_onload, main_onsave = onLoad, onSave
    assert(load("do local _ENV = EngineMode.author_env()\n" .. author_text .. "\nend", "=author", "t", _G))()
    _G.onLoad, _G.onSave = main_onload, main_onsave
    EngineMode.install()
    assert.is_function(EngineMode.author.onLoad, "PRECONDITION: the author's own onLoad runs too")
    assert.is_function(EngineMode.author.onSave, "PRECONDITION: the author's own onSave writes its part")
    assert.are.equal(main_onload, EngineMode.engine.onLoad, "PRECONDITION: the engine's onLoad captured")
    assert.are.equal(main_onsave, EngineMode.engine.onSave, "PRECONDITION: the engine's onSave captured")
    assert.are_not.equal(main_onload, onLoad, "PRECONDITION: onLoad is the combined dispatcher")
end

describe("S174 LD3-5: a mid-game reload of an agent game (the combined save, real JSON)", function()
    local before_g
    before_each(function()
        before_g = {}
        for k, v in pairs(_G) do
            before_g[k] = v
        end
        _tts_mock.snapshot()
        State.init()
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        Phases._action_mode = nil
        Phases._move_continuation = nil
        Flow._record = nil
        Bot._remote_reset()
        Bot._levels = {}
        Bot.vs_bot = false
        State.bot_players = {}
        State.remote_players = {}
        install_web()
        AgentLink.reset()
        AgentLink._parked = {}
        attrs = {}
        stub(_G.UI, "setAttribute", function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end)
        stub(_G, "printToAll", function() end)
        stub(_G, "broadcastToAll", function() end)
        -- REAL JSON: the bot_match harness's encoder and decoder
        stub(JSON, "encode", function(v)
            return Game.json(v)
        end)
        stub(JSON, "decode", function(s)
            local ok, v = pcall(Game.Intent.json_decode, s)
            return ok and v or nil
        end)
        install_build()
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
        for k in pairs(_G) do
            if before_g[k] == nil then
                rawset(_G, k, nil)
            end
        end
        for k, v in pairs(before_g) do
            rawset(_G, k, v)
        end
        _tts_mock.restore()
    end)

    it(
        "L1. the save restores the engine switch, round, units, the remote seat; the link unpaired; re-pair re-sends",
        function()
            -- an agent game, paired from the menu (Hard -> the panel -> the code), engine ON
            EngineMode.set_enabled(true)
            stub(Setup, "start_standard", function() end)
            _G.setupVsAgent({ color = "Red" })
            _G.onAgentCodeChanged(nil, "123456")
            _G.onAgentPair(nil)
            reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
            reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false })
            Bot.stop()
            State.set_bot_driving(true)
            assert.is_true(AgentLink.paired(), "PRECONDITION: paired")
            -- mid-round 3: Blue's action menu waits for the agent
            card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
            State.current_phase = "action"
            State.round = 3
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            State.active_player = "player2"
            State.initiative = "player2"
            Engagement.update()
            assert.is_true(Actions.begin_activation("T").valid)
            Phases._prompt_action()
            tick()
            assert.is_table(last("/decision"), "PRECONDITION: the decision reached the agent")
            local gid = AgentLink.game_id
            local gen0 = Bot.remote_status().gen

            local text = onSave()
            assert.is_string(text)
            local top = JSON.decode(text)
            assert.is_table(top, "the combined save decodes")
            assert.are.same({ enabled = true }, top.engine_mode)
            assert.is_string(top.author, "the official mod's own save, a string")
            assert.is_string(top.engine, "the engine's save, a string under `engine`")
            assert.is_nil(text:find("Bearer", 1, true))
            assert.is_nil(text:find(TOKEN, 1, true))
            local eng = JSON.decode(top.engine)
            assert.is_table(eng.bot_remote)
            assert.are.equal(3, eng.round)

            -- the reload: a fresh VM as far as the save can tell
            Bot.stop()
            Bot._remote_reset()
            State.bot_players = {}
            State.remote_players = {}
            Bot.vs_bot = false
            Bot.remote_sink = nil
            AgentLink.reset()
            AgentLink._parked = {}
            Actions._saved_activation = nil
            Phases._move_continuation = nil
            Phases._action_mode = nil
            Flow._record = nil
            Events.restore(PRISTINE_EVENTS)
            EffectRegistry.reset()
            State._on_pending_decision = nil
            EngineMode.enabled = false
            State.init()
            web.reqs = {}
            attrs = {}

            onLoad(text)

            -- catches: the engine switch read from the wrong key, the engine state not reaching main.lua's onLoad
            assert.is_true(EngineMode.enabled, "the Rules engine is ON again")
            assert.are.equal(3, State.round)
            assert.is_table(State.units.T, "the units are back")
            assert.is_table(State.units.R)
            assert.is_true(State.is_remote("player2"), "Blue is the agent's seat again")
            assert.are.equal("unpaired", AgentLink.state, "the link waits for a new code")
            assert.are.equal(gid, AgentLink.game_id, "the same agent game")
            assert.are.equal("true", attrs["engineAgentPanel.active"], "the pairing panel is requested")
            -- the menu comes back with the game (Flow's re-raise), and nothing reaches the bridge before Pair
            Bot.stop()
            State.set_bot_driving(true)
            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
            tick(5)
            for _, r in ipairs(web.reqs) do
                assert.are.equal("/pair_request", r.route, tostring(r.route))
            end
            -- the re-pair: hello with the saved game id, then the waiting decision is sent again
            _G.onAgentCodeChanged(nil, "222333")
            _G.onAgentPair(nil)
            reply(last("/pair"), 200, { ok = true, token = TOKEN .. "2" })
            local h = last("/hello")
            assert.are.equal(gid, h.body.game_id)
            reply(h, 200, { ok = true, agent = "connected", resumed = true })
            tick()
            local dec = last("/decision")
            assert.is_table(dec, "the waiting decision is re-sent after pairing")
            assert.are.equal("action_choose_action", dec.body.type)
            assert.is_true(dec.body.gen > gen0)
        end
    )

    -- The live result's signature: engine OFF, round 1, no units, the link off is what onLoad makes of a string that
    -- does not decode as the combined save (EngineMode.decode_saved: false, "", "") -- an empty one (a Save & Play
    -- reload hands onLoad ""), a cut one, a JSON-quoted copy of it -- never of the save itself (L1).
    for _, case in ipairs({
        { "empty (Save & Play's own onLoad)", "" },
        { "cut short", '{"engine_mode":{"enabled":true},"author":"{}","engine":"{\\"round\\":3' },
        { "quoted twice (a JSON string of the save)", '"{\\"engine_mode\\":{\\"enabled\\":true}}"' },
    }) do
        it("L2. " .. case[1] .. ": the live signature (the switch's default, round 1, no units, link off)", function()
            EngineMode.set_enabled(true)
            State.round = 3
            card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
            onLoad(case[2])
            assert.are.equal(EngineMode.DEFAULT_ENABLED, EngineMode.enabled)
            assert.are.equal(1, State.round)
            assert.is_nil(State.units.T)
            assert.are.equal("off", AgentLink.state)
        end)
    end
end)
