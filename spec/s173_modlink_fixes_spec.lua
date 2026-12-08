-- S173: the mod-link defects of live drive 2 (docs/progress/phase_4f.md section 9, LD2-1 .. LD2-6), each on the
-- path the mod takes (the remote seat of lua/bot.lua, lua/agent_view.lua's provider and deliveries, lua/agent_link.lua
-- paired through its real menu path), never the console's. The whole-game path over real HTTP is the probe,
-- scripts/agent_bridge/tests/test_modlink_probe.py; these are the parts it cannot reach headless (a standee whose base
-- is not the card's, a zone no point fits, a human's d20).
--
--   V   LD2-1  typed points: a free terrain / husk point, a deploy point, a move to a point at a code-only menu
--   R   LD2-2  the base the mod's deploy door measures (the standee's), the door's refusal before the engine, rings
--   N   LD2-3  a staged unit no point takes: one fact, at once
--   D   LD2-6  a human's terrain-order d20 (its die waiter, not UI_Decision.resolve) is in the agent's events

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
local HEAL = "Healing Light"
local TOKEN = "tok_S173_secret_0123456789abcdef"

local saved = {}
local said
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
            table.insert(web.reqs, {
                url = url,
                data = data,
                headers = headers or {},
                cb = cb,
                route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$"),
            })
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
    r.cb({ is_done = true, is_error = code >= 400, response_code = code, text = AgentView.json(body) })
end

local function tick(n)
    local w = nil
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        w = Bot.tick()
    end
    return w
end

---The menu path: Hard -> the code -> Pair -> /pair 200 -> /hello 200 (AgentView.install: the provider, the value
---provider, the journal). The loop parked: ticks by hand.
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

---The remote item in front of the agent now: its id and generation.
local function cur()
    local st = Bot.remote_status()
    assert(st.id, "no remote item")
    return st.id, st.gen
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

---Blue's deploy_place with one staged Raider (its card on the table: card_guid "c1"); `got` collects the answers.
local function blue_deploy(got, round)
    State.current_phase = "deploy"
    State.round = round or 1
    State.deploy_state = { staged = { player2 = { { card_name = RAIDER, card_guid = "c1", echo_paid = 2 } } } }
    State.set_pending_decision({
        type = "deploy_place",
        player_key = "player2",
        context = { staged = State.deploy_state.staged.player2, sub_phase = "placing" },
        callback = function(v)
            table.insert(got, v)
        end,
    })
    return State.pending_decision
end

---A table with one standee of `card` (guid "s1") and its card object ("c1"); bases by guid (inches).
local function table_with_standee(card, bases)
    local standee = {
        type = "Figurine",
        getName = function()
            return card
        end,
        getGUID = function()
            return "s1"
        end,
    }
    stub(_G, "getAllObjects", function()
        return { standee }
    end)
    stub(Bridge, "is_standee_object", function(o)
        return o == standee
    end)
    stub(Bridge, "get_base_radius", function(guid)
        return bases[guid] or 0.75
    end)
    stub(_G, "getObjectFromGUID", function(guid)
        if guid == "s1" then
            return standee
        end
        return nil
    end)
    return standee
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
    AgentView._radii, AgentView._radii_game, AgentView._find_memo = nil, nil, nil
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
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
    Bot.remote_values = nil
    Bot._remote_reset()
    AgentView.STANDEE_PLACE = nil
    AgentView._radii, AgentView._radii_game, AgentView._find_memo = nil, nil, nil
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State.game_result = nil
    State.placement = nil
    State.deploy_state = nil
    _tts_mock.restore()
end)

-- =========================================================================
-- V. LD2-1: typed points through the link
-- =========================================================================

describe("S173 V -- typed points through the link (LD2-1)", function()
    it("V1. a free terrain point at Blue's placement turn: the engine's check, then the bot's carry", function()
        pair_from_menu()
        stub(Placement, "drops_open", function()
            return true
        end)
        State.current_phase = "setup"
        State.placement = { stage = "terrain_1", turn = 2, _activated = true }
        Bot.set_remote_options(function()
            return { { label = "skip terrain", deliver = function() end } }
        end)
        local carried = {}
        stub(AgentView, "placement_answer", function(item, x, z, yaw)
            if x > 0 then
                return {
                    label = "terrain",
                    deliver = function()
                        table.insert(carried, { item.stage, x, z, yaw })
                    end,
                }
            end
            return nil, "it overlaps a placed piece"
        end)
        tick()
        local id, gen = cur()
        local ok, why = Bot.remote_answer(id, gen, { value = { destination = { -3, 1.1, 4 }, yaw = 90 } })
        -- catches: an off point delivered, or refused without the engine check's own reason
        assert.is_false(ok)
        assert.truthy(
            tostring(why):find("the engine's placement check refuses (-3,4): it overlaps a placed piece", 1, true)
        )
        assert.are.equal(0, #carried)
        id, gen = cur()
        ok, why = Bot.remote_answer(id, gen, { value = { destination = { 3, 1.1, 4 }, yaw = 90 } })
        -- catches: the live refusal "this step takes an option code" (a typed point at a decision-free step)
        assert.is_true(ok, tostring(why))
        assert.are.same({ { "terrain_1", 3, 4, 90 } }, carried)
    end)

    it("V2. a typed deploy point: the deploy check, then the standee carried to exactly that point", function()
        pair_from_menu()
        local got = {}
        local d = blue_deploy(got)
        Bot.set_remote_options(function()
            return { { label = "done", value = "done" } }
        end)
        table_with_standee(RAIDER, { s1 = 0.75, c1 = 0.75 })
        stub(Bridge, "validate_placement", function(_pk, p)
            return p[1] > 0, "standee base not fully inside deployment zone"
        end)
        local claimed = {}
        stub(Bridge, "claim_standee_for_card", function(name, pk, pos, cb)
            table.insert(claimed, { name, pk, pos })
            cb(true, "s1")
        end)
        tick()
        local id, gen = cur()
        local ok, why = Bot.remote_answer(id, gen, { value = { staged_idx = 1, position = { -3, 1.1, 4 } } })
        -- catches: a refused point sent to the engine, or refused without the door's own reason
        assert.is_false(ok)
        assert.truthy(tostring(why):find("the deploy check refuses (-3,4) for " .. RAIDER, 1, true), tostring(why))
        assert.truthy(tostring(why):find("not fully inside deployment zone", 1, true))
        assert.are.equal(0, #claimed)
        id, gen = cur()
        ok, why = Bot.remote_answer(id, gen, { value = { staged_idx = 1, position = { 3, 1.1, 4 } } })
        -- catches: the live refusal "this prompt moves a piece on the table" (deploy_place is code-only)
        assert.is_true(ok, tostring(why))
        assert.are.same({ RAIDER, "player2", { 3, 1.1, 4 } }, claimed[1])
        assert.are.equal(1, #got)
        assert.are.same({ 3, 1.1, 4 }, got[1].position)
        assert.is_table(got[1].standee_obj, "catches: the unit placed without its standee")
        assert.are_not.equal(d, nil)
    end)

    it("V3. a move to a point at a menu whose cast row carries a card capture (code-only)", function()
        pair_from_menu()
        blue_menu()
        Bot.set_remote_options(function()
            return {
                {
                    label = "cast",
                    value = { action = "spell", card_name = HEAL },
                    before = function() end,
                },
                { label = "move", value = { action = "move", destination = { 2, 1.1, 0 } } },
                { label = "end", value = "end" },
            }
        end)
        tick()
        local id, gen = cur()
        local ok, why = Bot.remote_answer(id, gen, { value = { action = "move", destination = { 1, 1.1, 1 } } })
        -- catches: the live refusal "this prompt moves a piece on the table" ('move X,Z', 'move toward husk_2')
        assert.is_true(ok, tostring(why))
        local p = State.units.T.position
        assert.is_true(math.abs(p[1] - 1) < 0.01 and math.abs(p[3] - 1) < 0.01, "T moved to the agent's point")
        -- a value of another action stays code-only there
        tick()
        id, gen = cur()
        local ok2, why2 = Bot.remote_answer(id, gen, { value = { action = "attack", target_id = "R" } })
        assert.is_false(ok2)
        assert.truthy(tostring(why2):find("option code", 1, true))
    end)

    it("V4. the yaw of a placement answer passes the remote check; on any other answer it does not", function()
        local v = Bot.remote_check_value({ destination = { 1, 2 }, yaw = 90 })
        assert.are.same({ destination = { 1, 1.1, 2 }, yaw = 90 }, v)
        assert.is_nil(Bot.remote_check_value({ action = "move", destination = { 1, 2 }, yaw = 90 }))
        assert.is_nil(Bot.remote_check_value({ yaw = 90 }))
        assert.is_nil(Bot.remote_check_value({ destination = { 1, 2 }, yaw = "90" }))
    end)

    it("V5. a switch to the bot drops the value provider with the option provider", function()
        pair_from_menu()
        assert.are.equal(AgentView.values, Bot.remote_values)
        Bot.set_remote("player2", true)
        AgentLink.switch_to_normal()
        assert.is_nil(Bot.remote_values)
    end)
end)

-- =========================================================================
-- R. LD2-2: the base the mod's door measures
-- =========================================================================

describe("S173 R -- the deploy door's base through the link (LD2-2)", function()
    it("R1. the mod checks a deploy point with the standee's base, the console with the modelless one", function()
        table_with_standee(RAIDER, { s1 = 0.6, c1 = 1.5 })
        local entry = { card_name = RAIDER, card_guid = "c1" }
        -- the console's door places with no standee: the card object's base
        assert.are.same({ 1.5 }, AgentView.place_radii(entry))
        AgentView.STANDEE_PLACE = true
        AgentView._radii = nil
        -- catches: the mod listing points by the card's base while its door measures the standee (live: listed
        -- reinforcement points refused, "reraised", the decision number advancing each time)
        assert.are.same({ 0.6 }, AgentView.place_radii(entry))
        local seen = {}
        stub(Bridge, "validate_placement", function(_pk, _p, _obj, _card, r)
            table.insert(seen, r)
            return r == 0.6
        end)
        State.deploy_state = { staged = { player2 = { entry } } }
        assert.is_true(AgentView.place_ok("player2", 1, { 3, 1.1, 4 }))
        assert.are.same({ 0.6 }, seen)
    end)

    it("R2. the door refuses a point the claimed standee does not fit: the same decision, its reason", function()
        pair_from_menu()
        local got = {}
        blue_deploy(got, 2)
        Bot.set_remote_options(function()
            return { { label = "done", value = "done" } }
        end)
        table_with_standee(RAIDER, { s1 = 0.6, c1 = 0.6 })
        -- the listing's check passes; the door, with the standee in hand, refuses
        stub(Bridge, "validate_placement", function(_pk, _p, obj)
            if obj then
                return false, "no valid reinforcement anchor nearby"
            end
            return true
        end)
        local back = {}
        stub(Bridge, "claim_standee_for_card", function(_name, _pk, _pos, cb)
            cb(true, "s1")
        end)
        stub(Bridge, "return_standee_to_origin", function(guid)
            table.insert(back, guid)
        end)
        tick()
        local id, gen = cur()
        local ok, why = Bot.remote_answer(id, gen, { value = { staged_idx = 1, position = { 3, 1.1, 4 } } })
        -- catches: the point handed to the engine anyway (its Place failed re-raise: "reraised", a new id)
        assert.is_false(ok)
        assert.truthy(tostring(why):find("with its standee's base", 1, true), tostring(why))
        assert.truthy(tostring(why):find("no valid reinforcement anchor nearby", 1, true))
        assert.are.equal(0, #got)
        assert.are.same({ "s1" }, back, "the standee goes back")
        local st = Bot.remote_status()
        assert.are.equal(id, st.id, "the same decision, not a new id")
        assert.are.equal(1, st.refusals)
    end)

    it("R3. from round 2 the list has reinforcement points beside a full set of zone points", function()
        AgentView.C.me = "player2"
        State.current_phase = "deploy"
        State.round = 3
        card_unit("A", "player2", { 0, 1, 0 }, RAIDER)
        State.units.A.deployed_this_round = false
        State.deploy_state = { staged = { player2 = { { card_name = RAIDER } } } }
        local d = {
            type = "deploy_place",
            player_key = "player2",
            context = { staged = State.deploy_state.staged.player2 },
        }
        State.pending_decision = d
        -- the bot's list: eight zone points (the live list in rounds 3 and 4)
        stub(AgentView, "bot_answers", function()
            local out = {}
            for k = 1, 8 do
                out[k] = { label = "place", value = { staged_idx = 1, position = { 10 + k * 0.5, 1.1, 12 } } }
            end
            return out
        end)
        stub(Bot, "deploy_points", function()
            return {}
        end)
        stub(Bridge, "validate_placement", function()
            return true
        end)
        stub(Bridge, "worst_overlap", function()
            return nil
        end)
        local opts = AgentView.options({ kind = "decision", pk = "player2", decision = d })
        local near = 0
        for _, o in ipairs(opts) do
            if o.kind == "place" and o.x and math.sqrt(o.x ^ 2 + o.z ^ 2) < 3 then
                near = near + 1
            end
        end
        -- catches: rings listed only while fewer than four points were listed (the live rounds 3 and 4)
        assert.are.equal(AgentView.RING_LIST, near)
    end)
end)

-- =========================================================================
-- N. LD2-3: a staged unit no point takes
-- =========================================================================

describe("S173 N -- a staged unit no point takes (LD2-3)", function()
    it("N1. the prompt says it as one fact, and a typed point for it says it at once", function()
        AgentView.C.me = "player2"
        State.current_phase = "deploy"
        State.round = 2
        State.deployment_zone = { player1 = 1, player2 = 4 }
        card_unit("A", "player2", { 0, 1, 0 }, RAIDER)
        State.units.A.deployed_this_round = false
        State.deploy_state = { staged = { player2 = { { card_name = RAIDER } } } }
        local d = {
            type = "deploy_place",
            player_key = "player2",
            context = { staged = State.deploy_state.staged.player2 },
        }
        State.pending_decision = d
        stub(AgentView, "bot_answers", function()
            return { { label = "done", value = "done" } }
        end)
        stub(Bot, "deploy_points", function()
            return {}
        end)
        local calls = 0
        stub(Bridge, "validate_placement", function()
            calls = calls + 1
            return false, "standee base not fully inside deployment zone"
        end)
        assert.is_nil(AgentView.find_place("player2", 1))
        assert.is_true(calls > 700, "the fan and the rings were searched: " .. calls)
        local item = { kind = "decision", pk = "player2", decision = d }
        AgentView.cur.full = AgentView.options(item)
        AgentView.cur.full_item = item
        local res = AgentView._l.describe(item)
        -- catches: "no listed point ... a free 'place X,Z' is judged by the engine" (twenty probes live)
        assert.truthy(res.info:find("NO POINT for " .. RAIDER, 1, true), res.info)
        assert.truthy(res.info:find('refuses every point of a 0.25" fan over your whole zone', 1, true), res.info)
        assert.truthy(res.info:find("rings round your units", 1, true), res.info)
        assert.is_nil(res.info:find("is judged by the engine", 1, true), res.info)
        local q = AgentView.query({ op = "check_place", target = { 13, -13 }, name = RAIDER })
        assert.is_true(q.no_point)
        assert.truthy(q.refused:find("no point takes " .. RAIDER .. " now", 1, true), q.refused)
    end)
end)

-- =========================================================================
-- D. LD2-6: a human's terrain-order d20
-- =========================================================================

describe("S173 D -- a human seat's terrain-order roll reaches the agent (LD2-6)", function()
    it("D1. Red rolls its own d20 (the die waiter): the line is in Blue's events, once", function()
        pair_from_menu()
        State.current_phase = "setup"
        State.bot_players.player1 = nil
        Bidding.roll_off("player1", "player2", { label = "TERRAIN ORDER" }, function() end)
        local d = State.pending_decision
        assert.truthy(d and d.player_key == "player1", "precondition: Red's roll")
        if not Combat._roll_waiters.player1 then
            UI_Decision._show_setup_bid_tiebreak_roll(d)
        end
        assert.is_function(Combat._roll_waiters.player1, "precondition: the human's die waiter")
        Combat._roll_waiters.player1(13)
        assert.are_not.equal(d, State.pending_decision, "precondition: Red's roll resolved")
        local ev = table.concat(AgentView.journal_events("player2"), "\n")
        -- catches: the human's roll answered past UI_Decision.resolve, so only Blue's roll was told (live game 1)
        assert.truthy(ev:find("player1 (Red) rolled 13 for terrain order", 1, true), ev)
        local _, n = ev:gsub("rolled 13", "")
        assert.are.equal(1, n)
    end)

    it("D2. one roll seen by both doors (the resolve wrapper and the die waiter) is one line", function()
        pair_from_menu()
        State.current_phase = "setup"
        Bidding.roll_off("player1", "player2", { label = "TERRAIN ORDER" }, function() end)
        local d = State.pending_decision
        AgentView.journal_events("player2")
        AgentView.on_decision(d, 7)
        AgentView.on_decision(d, 7)
        local ev = table.concat(AgentView.journal_events("player2"), "\n")
        local _, n = ev:gsub("rolled 7 for terrain order", "")
        -- catches: the waiter's line and the resolve wrapper's line both kept
        assert.are.equal(1, n, ev)
    end)
end)
