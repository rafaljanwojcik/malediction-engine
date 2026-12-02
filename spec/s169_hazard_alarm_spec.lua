-- luacheck: globals C
-- S169 (agent bridge round 17b): the answer's `alarm` ("the enemy acted against you", core.py's plan stop) counts
-- only the damage the ENEMY dealt (scripts/agent_bridge/bridge.lua answer() and AB.install_damage_log). Until 17b
-- every hp loss of an own unit was an alarm once any "[OPP]" line (an enemy's answer, a pass included) was printed
-- during the answer: the seat's own move into Hazardous terrain, its own activation-start tick, its own Decaying,
-- Recoil and Death Throes all read "M2 took 3 damage" as the enemy's act. docs/dev/agent_bridge.md "Round 17b".
--
-- Each example delivers a real `answer` request through AB.call; the console's `send` (the engine running on) is
-- the example's: it applies the damage with the engine's own context shapes (terrain.lua's {source = "terrain"},
-- templates.lua's nil for Decaying / Recoil / Noxious Fumes / Death Throes, an attack's source_unit_id) and prints
-- the enemy's answer line the console would print.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local PENITENT = "Revalis Penitent" -- Decaying, Noxious Fumes
local ATHAN = "Athan, Prime Decimator" -- Recoil
local FLESHRIPPER = "Fleshripper" -- Death Throes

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

describe("S169 the answer's alarm counts only the enemy's damage", function()
    local saved, AB, pd_victim, hold
    before_each(function()
        _tts_mock.snapshot()
        saved = {
            apply_damage = Combat.apply_damage,
            process_defeat = Combat.process_defeat,
            force_push = Movement.force_push,
            force_pull = Movement.force_pull,
            teleport_unit = Movement.teleport_unit,
            fire_swap_moves = Movement.fire_swap_moves,
            send = rawget(_G, "send"),
        }
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        State.terrain_pieces = {}
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", {
            me = "player1",
            log = {},
            log_seat = {},
            shapes = {
                refused = function()
                    return false
                end,
            },
        })
        -- the engine's sync forced move (movement.lua force_push: its on_move_resolved runs the Hazardous tick
        -- inline) and a Death Throes defeat (its AoE: a no-context damage while the unit is being defeated), as
        -- the examples need them; the bridge's hooks wrap these
        Movement.force_push = function(uid)
            Combat.apply_damage(uid, 3, { source = "terrain", source_context = { terrain_guid = "t1" } })
        end
        pd_victim = nil
        Combat.process_defeat = function()
            if pd_victim then
                Combat.apply_damage(pd_victim, 2, nil)
            end
        end
        -- a damage whose tail waits on a prompt (a lethal window the seat must answer): the health is down, its
        -- on_complete not run yet when the answer returns
        hold = false
        local real_ad = saved.apply_damage
        Combat.apply_damage = function(tid, amount, context, on_complete, ...)
            if hold and State.units[tid] then
                State.units[tid].health = math.max(0, State.units[tid].health - amount)
                return
            end
            return real_ad(tid, amount, context, on_complete, ...)
        end
        AB = dofile("scripts/agent_bridge/bridge.lua")
        AB.seat_hooks = true -- the console's other seat hooks are not this spec's
        AB.install_damage_log()
    end)
    after_each(function()
        Combat.apply_damage = saved.apply_damage
        Combat.process_defeat = saved.process_defeat
        Movement.force_push = saved.force_push
        Movement.force_pull = saved.force_pull
        Movement.teleport_unit = saved.teleport_unit
        Movement.fire_swap_moves = saved.fire_swap_moves
        rawset(_G, "send", saved.send)
        if State then
            State.bot_players = {}
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    ---An enemy answer line as helpers.lua prints it (tagged with the seat that answered).
    local function opp_line(text)
        C.log[#C.log + 1] = "[OPP] " .. text .. " (act=nil)"
        C.log_seat[#C.log] = "player2"
    end

    ---The seat's action menu for `uid`, then a raw move answer whose delivery runs `engine`; the reply.
    local function answer_move(uid, engine)
        State.current_activation = { unit_id = uid, ap = 2, ap_remaining = 2 }
        local item = {
            pk = "player1",
            kind = "decision",
            decision = { type = "action_choose_action", player_key = "player1", context = { unit_id = uid } },
        }
        C.pending = item
        AB.cur = AB.cur or { id = 0 }
        AB.cur.full_item, AB.cur.full = item, {}
        rawset(_G, "send", function()
            engine()
            C.pending = nil -- the enemy decides next
        end)
        local u = State.units[uid]
        local req = {
            op = "answer",
            value = { action = "move", destination = { u.position[1] + 0.5, 1.1, u.position[3] } },
        }
        local out = AB.call(Game.json(req))
        return Game.Intent.json_decode(out)
    end

    local function alarms(r)
        return table.concat(r.alarm or {}, "; ")
    end

    it("fixtures: the cards these examples rest on", function()
        local function has(card, sk)
            for _, s in ipairs(CARD_DB[card].skills or {}) do
                if s.name == sk then
                    return true
                end
            end
            return false
        end
        assert.is_true(has(PENITENT, "Decaying"))
        assert.is_true(has(PENITENT, "Noxious Fumes"))
        assert.is_true(has(ATHAN, "Recoil"))
        assert.is_true(has(FLESHRIPPER, "Death Throes"))
        assert.is_false(has(MAULER, "Decaying") or has(MAULER, "Recoil") or has(MAULER, "Death Throes"))
    end)

    it("the seat's own move into Hazardous terrain is no enemy act, an enemy's pass line or not", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 10)
        card_unit("e", "player2", { 0, 1.1, 20 }, MAULER)
        local r = answer_move(m, function()
            State.units[m].position = { 0.5, 1.1, 0 }
            Combat.apply_damage(m, 3, { source = "terrain", source_context = { terrain_guid = "t1" } })
            opp_line("everkeep_reliquary -> pass")
        end)
        assert.are.equal(7, State.units[m].health, "precondition: the terrain's damage landed")
        assert.is_nil(r.alarm, alarms(r))
        -- the event line still says what it was
        local ev = table.concat(r.events or {}, "\n")
        assert.truthy(ev:find("lost 3 health to Hazardous terrain", 1, true), ev)
    end)

    it("a real enemy hit in the same move still alarms, with the enemy's damage only", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 10)
        local e = card_unit("e", "player2", { 0, 1.1, 20 }, MAULER)
        local r = answer_move(m, function()
            opp_line("retaliation_offer -> retaliate")
            Combat.apply_damage(m, 2, { source = "attack", source_unit_id = e })
            Combat.apply_damage(m, 3, { source = "terrain", source_context = { terrain_guid = "t1" } })
        end)
        assert.are.equal(5, State.units[m].health)
        assert.are.equal(AB.code(m) .. " took 2 damage", alarms(r))
    end)

    it("terrain damage from a forced move (an enemy's push) is still the enemy's", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 10)
        card_unit("e", "player2", { 0, 1.1, 20 }, MAULER)
        local r = answer_move(m, function()
            opp_line("knockback_decision -> push 1 in 1")
            Movement.force_push(m, { 0, 1.1, -1 }, 1)
        end)
        assert.are.equal(7, State.units[m].health)
        assert.are.equal(AB.code(m) .. " took 3 damage", alarms(r))
    end)

    it("a defeat by its own Hazardous move still alarms as before (round 16: any defeat with an enemy line)", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 3)
        card_unit("e", "player2", { 0, 1.1, 20 }, MAULER)
        local r = answer_move(m, function()
            Combat.apply_damage(m, 3, { source = "terrain", source_context = { terrain_guid = "t1" } })
            opp_line("everkeep_reliquary -> pass")
        end)
        assert.are.equal(AB.code(m) .. " defeated", alarms(r))
    end)

    it("its own Decaying at its activation start is no enemy act; an enemy's Noxious Fumes is", function()
        local p = card_unit("p", "player1", { 0, 1.1, 0 }, PENITENT, 10)
        local m = card_unit("m", "player1", { 20, 1.1, 0 }, MAULER, 10)
        local ep = card_unit("ep", "player2", { 20, 1.1, 1.5 }, PENITENT)
        local lvl = function(uid, name)
            local sid = EffectRegistry.primary_source(uid, name)
            return EffectRegistry._effects[sid].level
        end
        local dec, nox = lvl(p, "Decaying"), lvl(ep, "Noxious Fumes")
        assert.is_true((dec or 0) > 0 and (nox or 0) > 0, "precondition: both levels")
        assert.is_true(Movement.is_within(ep, m, 6), "precondition: the enemy's Fumes reach M2")
        local r = answer_move(p, function()
            -- the engine's on_activate self_damage (templates.lua: no context)
            Combat.apply_damage(p, dec, nil)
            opp_line("everkeep_reliquary -> pass")
        end)
        assert.is_nil(r.alarm, alarms(r))
        r = answer_move(m, function()
            opp_line("everkeep_reliquary -> pass")
            -- the engine's on_activate_aura deal_damage (templates.lua: no context, the aura source as killer)
            Combat.apply_damage(m, nox, nil)
        end)
        assert.are.equal(AB.code(m) .. " took " .. nox .. " damage", alarms(r))
    end)

    it("its own Recoil is no enemy act", function()
        local a = card_unit("a", "player1", { 0, 1.1, 0 }, ATHAN, 10)
        card_unit("e", "player2", { 0, 1.1, 20 }, MAULER)
        local r = answer_move(a, function()
            opp_line("retaliation_offer -> decline")
            -- templates.lua on_attack_resolved self_damage: def.damage 1, no context
            Combat.apply_damage(a, 1, nil)
        end)
        assert.are.equal(9, State.units[a].health)
        assert.is_nil(r.alarm, alarms(r))
    end)

    it("Death Throes of an own unit is no enemy act; an enemy's Death Throes is", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 10)
        local f = card_unit("f", "player1", { 1.5, 1.1, 0 }, FLESHRIPPER, 1)
        local ef = card_unit("ef", "player2", { 0, 1.1, 20 }, FLESHRIPPER, 1)
        local m2 = card_unit("m2", "player1", { 0, 1.1, 18.5 }, MAULER, 10)
        local function dying(uid, victim)
            pd_victim = victim
            Combat.process_defeat(uid, nil)
            pd_victim = nil
        end
        local r = answer_move(m, function()
            opp_line("everkeep_reliquary -> pass")
            dying(f, m)
        end)
        assert.are.equal(8, State.units[m].health)
        assert.is_nil(r.alarm, alarms(r))
        r = answer_move(m2, function()
            opp_line("everkeep_reliquary -> pass")
            dying(ef, m2)
        end)
        assert.are.equal(AB.code(m2) .. " took 2 damage", alarms(r))
    end)

    it("the view's own unit rows carry `self_lost` (core.py's two-seat read); the enemy's rows never", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 10)
        local e = card_unit("e", "player2", { 0, 1.1, 20 }, MAULER, 10)
        answer_move(m, function()
            Combat.apply_damage(m, 3, { source = "terrain", source_context = { terrain_guid = "t1" } })
            Combat.apply_damage(m, 2, { source = "attack", source_unit_id = e })
            -- the enemy's own Hazardous tick: its side's, and not this seat's to read
            Combat.apply_damage(e, 3, { source = "terrain", source_context = { terrain_guid = "t1" } })
        end)
        assert.are.equal(3, AB.self_lost_of(m))
        assert.are.equal(3, AB.self_lost_of(e))
        AB.enter_seat("player1")
        local v = AB.view(m)
        AB.leave_seat()
        local rows = {}
        for _, row in ipairs(v.units or {}) do
            rows[row.card .. (row.mine and ":mine" or ":theirs")] = row
        end
        assert.are.equal(3, rows[MAULER .. ":mine"].self_lost, Game.json(v.units))
        assert.is_nil(rows[MAULER .. ":theirs"].self_lost, Game.json(v.units))
    end)

    it("own damage of an EARLIER answer does not hide the enemy's damage in this one", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 10)
        local e = card_unit("e", "player2", { 0, 1.1, 20 }, MAULER)
        answer_move(m, function()
            Combat.apply_damage(m, 3, { source = "terrain", source_context = { terrain_guid = "t1" } })
        end)
        local r = answer_move(m, function()
            opp_line("retaliation_offer -> retaliate")
            Combat.apply_damage(m, 2, { source = "attack", source_unit_id = e })
        end)
        assert.are.equal(5, State.units[m].health)
        assert.are.equal(AB.code(m) .. " took 2 damage", alarms(r))
    end)

    it("own damage still waiting on a prompt when the answer returns is counted as its own", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 10)
        local e = card_unit("e", "player2", { 0, 1.1, 20 }, MAULER)
        local r = answer_move(m, function()
            opp_line("retaliation_offer -> retaliate")
            Combat.apply_damage(m, 2, { source = "attack", source_unit_id = e })
            hold = true
            Combat.apply_damage(m, 3, { source = "terrain", source_context = { terrain_guid = "t1" } }, function() end)
            hold = false
        end)
        assert.are.equal(5, State.units[m].health)
        assert.are.equal(AB.code(m) .. " took 2 damage", alarms(r))
    end)

    it("no enemy line, no alarm (as before)", function()
        local m = card_unit("m", "player1", { 0, 1.1, 0 }, MAULER, 10)
        local e = card_unit("e", "player2", { 0, 1.1, 20 }, MAULER)
        local r = answer_move(m, function()
            Combat.apply_damage(m, 2, { source = "attack", source_unit_id = e })
        end)
        assert.is_nil(r.alarm, alarms(r))
    end)
end)
