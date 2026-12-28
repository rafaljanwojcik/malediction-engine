-- S350 step 13 (planeval13), the console's damage log (scripts/agent_bridge/bridge.lua AB.install_damage_log):
--
-- M35 (002 p1, 020 p1): an attack under Writhing Pain's Frailty 2 printed "rolled damage 3" and no line for the 5 the
--   target suffered (attack damage had no "[damage]" line at all). C23 (021 p2): "graze, rolled damage 1; Resistance 1
--   applies" left the 0 dealt unsaid. Now an attack's damage gets one line when what landed differs from the roll.
-- M55 (017 p2, 018 p2): a unit's "[damage]" line came after its own Last Wail action: the line was written at
--   apply_damage's end, after the on_lethal_damage drain (Last Wail is one of its continuations). Now it is written
--   where the damage lands.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end
local function keep(tbl, key)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = {},
        max_health = stats.hp,
        health = health or stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    State.current_phase = "action"
    State.round = 3
    State.bot_players = {}
    State.remote_players = {}
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    keep(Combat, "apply_damage")
    keep(Combat, "recover_health")
    keep(Combat, "process_defeat")
    keep(GameLog, "damage")
    for _, name in ipairs({ "force_push", "force_pull", "teleport_unit", "fire_swap_moves" }) do
        keep(Movement, name)
    end
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
    _tts_mock.restore()
end

local function console()
    rawset(_G, "GAME_REF", Game)
    local log = {}
    rawset(_G, "C", {
        me = "player1",
        log = log,
        offered = function(_, list)
            return list
        end,
    })
    local AB = dofile("scripts/agent_bridge/bridge.lua")
    AB.install_damage_log()
    return AB, log
end

local function count(list, s)
    local n = 0
    for _, l in ipairs(list) do
        if tostring(l):find(s, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function index_of(list, s)
    for i, l in ipairs(list) do
        if tostring(l):find(s, 1, true) then
            return i
        end
    end
    return nil
end

local function change_by(n)
    Events.on("on_damage_about_to_be_dealt", function(p)
        if p.target_id == "v" then
            p.amount = math.max(0, p.amount + n)
        end
    end, { source_id = "s350_change" })
end

describe("S350 step 13 M35: an attack's damage that differs from its roll gets a line", function()
    before_each(fresh)
    after_each(teardown)

    it("A1. 3 rolled, 5 landed (an extra of 2, as Frailty 2): 'suffered 5 from the attack (rolled 3'", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 10)
        change_by(2)
        Combat.apply_damage("v", 3, { source = "attack", source_unit_id = "a" })
        local all = table.concat(log, " | ")
        assert.are.equal(1, count(log, "[damage] \1v\1 (Mashr) suffered 5 from the attack (rolled 3"), all)
        -- the parsers' 'lost N health to' line is not written for an attack (core.py DAMAGE_LINE counts it apart)
        assert.are.equal(0, count(log, "health to"), all)
    end)

    it("A2. the async shape gives the same line once", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 10)
        change_by(2)
        local done = false
        Combat.apply_damage("v", 3, { source = "attack", source_unit_id = "a" }, function()
            done = true
        end)
        assert.is_true(done, "PRECONDITION: the damage completed")
        assert.are.equal(1, count(log, "suffered 5 from the attack (rolled 3"), table.concat(log, " | "))
    end)

    it("A3. no line when the damage that landed is the damage rolled", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 10)
        Combat.apply_damage("v", 3, { source = "attack", source_unit_id = "a" })
        assert.are.equal(0, count(log, "suffered"), table.concat(log, " | "))
    end)

    it("A4. a reduction to nothing (as Resistance 1 on a graze of 1): 'suffered 0 ... (rolled 1'", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 10)
        change_by(-1)
        Combat.apply_damage("v", 1, { source = "attack", source_unit_id = "a" })
        assert.are.equal(1, count(log, "suffered 0 from the attack (rolled 1"), table.concat(log, " | "))
    end)

    it("A5. a spell's damage keeps its own line and gets no attack line", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 10)
        change_by(2)
        Combat.apply_damage("v", 3, { source = "spell" })
        local all = table.concat(log, " | ")
        assert.are.equal(1, count(log, "lost 5 health to a spell"), all)
        assert.are.equal(0, count(log, "suffered"), all)
    end)
end)

describe("S350 step 13 M55: the damage line is written where the damage lands", function()
    before_each(fresh)
    after_each(teardown)

    it("L1. a lethal spell: its damage line comes before what the on_lethal_damage drain logs (Last Wail)", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 2)
        Events.on("on_lethal_damage", function(p)
            if p.target_id == "v" then
                log[#log + 1] = "LAST-WAIL-MARK"
            end
        end, { source_id = "s350_wail" })
        Combat.apply_damage("v", 5, { source = "spell" }, function() end)
        local all = table.concat(log, " | ")
        local dmg, mark = index_of(log, "lost 2 health to a spell"), index_of(log, "LAST-WAIL-MARK")
        assert.is_not_nil(mark, "PRECONDITION: the on_lethal_damage drain ran: " .. all)
        assert.is_not_nil(dmg, all)
        assert.is_true(dmg < mark, all)
        -- and it is written once, with its 'was dealt' line beside it
        assert.are.equal(1, count(log, "lost 2 health to a spell"), all)
        assert.are.equal(1, count(log, "was dealt 5, more than the 2 health it had"), all)
    end)

    it("L2. a damage that never lands (fully prevented) writes no line", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 10)
        change_by(-10)
        Combat.apply_damage("v", 3, { source = "spell" })
        assert.are.equal(0, count(log, "[damage]"), table.concat(log, " | "))
    end)
end)

describe("S350 step 13 M44: a carrier's own Fang cost arrives marked self from the real row", function()
    before_each(function()
        fresh()
        Actions.reset()
        keep(Combat, "_die_override")
        keep(Combat, "_die_override_persist")
    end)
    after_each(function()
        Combat._die_override, Combat._die_override_persist = nil, nil
        teardown()
    end)

    it("F1. the bridge's judge (AB.enemy_caused) marks the Fang bearer's own cost; the enemy's hit is not", function()
        local AB = console()
        AB.attack_watch_ensure()
        card_unit("k", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("e", "player2", { 1.6, 1, 0 }, "Boneclaw Raider")
        EffectRegistry.register_unit_skills("k")
        EffectRegistry.register_unit_skills("e")
        local ok, why = EffectRegistry.equip_attachment("k", "Fang of the Damned", nil, { reason = "transfer" })
        assert(ok, "PRECONDITION: equip Fang: " .. tostring(why))
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player, State.initiative = "player1", "player1"
        Engagement.update()
        local r = Actions.begin_activation("k")
        assert(r and r.valid ~= false, "PRECONDITION: activation: " .. tostring(r and r.reason))
        AB._hits = { seq = 0, list = {} }
        Combat._die_override, Combat._die_override_persist = 15, true
        local res = nil
        Actions.use_fang("k", "e", "melee", function(x)
            res = x
        end)
        assert.is_table(res, "PRECONDITION: Fang resolved")
        Combat.apply_damage("k", 2, { source = "attack", source_unit_id = "e" })
        local rows = AB.quiet_carriers_hit("player1")
        assert.are.equal(2, #rows, AB.json(rows))
        assert.are.equal(3, rows[1].amount, AB.json(rows))
        assert.is_true(rows[1].self, AB.json(rows))
        assert.is_nil(rows[2].self, AB.json(rows))
    end)
end)
