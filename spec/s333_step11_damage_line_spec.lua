-- S333 step 11 (F27, pilot report r019): "[damage] E3 lost 1 health to a spell" when the spell dealt 3 to a unit
-- with 1 health left. The console's damage line (scripts/agent_bridge/bridge.lua AB.install_damage_log) said only
-- the health lost (capped at what the unit had), never the damage dealt.
--
-- The fix keeps the damage line byte-for-byte (core.py DAMAGE_LINE and mine_games.py DMG_RE read its source to the
-- end of the line) and adds a second line when the damage that landed (after every reduction: the figure the
-- engine's GameLog.damage gets at the one place damage lands) is more than the health lost.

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

describe("S333 step 11 F27: the console's damage line says the damage dealt past the health", function()
    before_each(fresh)
    after_each(teardown)

    it("D1. 3 dealt to a unit with 1 health: the damage line is kept, a second line says 3 dealt", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 1)
        Combat.apply_damage("v", 3, { source = "spell" })
        local all = table.concat(log, " | ")
        assert.are.equal(1, count(log, "[damage] \1v\1 (Mashr) lost 1 health to a spell"), all)
        assert.are.equal(1, count(log, "[damage] \1v\1 (Mashr) was dealt 3, more than the 1 health it had"), all)
        -- the parsers' pattern still reads the first line whole (core.py DAMAGE_LINE / mine_games.py DMG_RE)
        assert.are.equal(1, count(log, "health to a spell"), all)
    end)

    it("D2. the async shape (an on_complete) gives the same two lines", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 2)
        local done = false
        Combat.apply_damage("v", 5, { source = "spell" }, function()
            done = true
        end)
        assert.is_true(done, "PRECONDITION: the damage completed")
        local all = table.concat(log, " | ")
        assert.are.equal(1, count(log, "lost 2 health to a spell"), all)
        assert.are.equal(1, count(log, "was dealt 5, more than the 2 health it had"), all)
    end)

    it("D3. no second line when the damage did not go past the health", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 4)
        Combat.apply_damage("v", 3, { source = "spell" })
        local all = table.concat(log, " | ")
        assert.are.equal(1, count(log, "lost 3 health to a spell"), all)
        assert.are.equal(0, count(log, "was dealt"), all)
    end)

    it("D4. the figure is the damage that landed after a reduction, not the amount asked", function()
        local _, log = console()
        card_unit("v", "player2", { 0, 1, 0 }, MASHR, 1)
        Events.on("on_damage_about_to_be_dealt", function(p)
            if p.target_id == "v" then
                p.amount = p.amount - 1
            end
        end, { source_id = "s333_reduce" })
        Combat.apply_damage("v", 4, { source = "spell" })
        local all = table.concat(log, " | ")
        assert.are.equal(1, count(log, "lost 1 health to a spell"), all)
        assert.are.equal(1, count(log, "was dealt 3, more than the 1 health it had"), all)
        assert.are.equal(0, count(log, "was dealt 4"), all)
    end)
end)
