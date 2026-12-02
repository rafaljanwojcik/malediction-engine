-- S120 (phase 3L step 13): actions that cost nothing are never vetoed.
--
--   F   key "free_strike": opp_answers' "fed" demotion skips an attack by a
--       unit that dies where it stands anyway (Q G1 R4, the engaged Shade); an
--       activation about to END in an enemy's reach attacks instead; Pray
--       leads only for the echo it can still gain
--   N   key "new_exposure": the joint no-go forbids only NEW exposure -- a
--       charge that lands no more exposed than the unit stands, a move to
--       the cell a shooter shoots from
--   C   key "claim_reach": a deny walk's candidates the engine refuses for
--       their destination spend no try (S G1 R6, the Herald)
--
-- Every unit is a REAL CARD_DB row; the boards are PLACED (said at each).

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

local PRISTINE_EVENTS = Events.snapshot()
local PP = Bot._PP
local H = Bot._H

local R = 0.75

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, card_name, x, z, opts)
    opts = opts or {}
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
        position = { x, 1, z },
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = opts.health or stats.hp,
        exhausted = opts.exhausted or false,
        base_radius = opts.radius or R,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1, z }, active = true }
end

local function dist(a, b)
    return math.sqrt((a[1] - b[1]) ^ 2 + (a[3] - b[3]) ^ 2)
end

local function activate(uid, ap)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
    if ap then
        State.current_activation.ap = ap
    end
end

local function menu(uid)
    H.reset()
    PP.joint_mem = {}
    Engagement.update()
    local d = {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
    local ok, list = pcall(Bot.action_answers, d)
    assert(ok, tostring(list))
    return list
end

local function off(pk, ...)
    local t = {}
    for _, k in ipairs({ ... }) do
        t[k] = true
    end
    Bot.TUNE_OFF[pk] = t
end

local function scope(fn)
    H.reset()
    PP.joint_mem = {}
    return H.scope(fn)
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
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    State._legacy_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].echo = 0
        State.players[pk].mastery = 10
    end
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot._route_hint = {}
    Bot._route_read = {}
    PP.reset_game_state()
    Combat._die_override = nil
    Combat._die_override_persist = false
    H.reset()
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    Bot.set_level("player2", "hard")
end)

after_each(function()
    for i = #saved, 1, -1 do
        local s = saved[i]
        s.tbl[s.key] = s.val
    end
    saved = {}
    H.reset()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    Bot._sample_memo = nil
    PP.reset_game_state()
    State.pending_decision = nil
    State._legacy_effects = {}
    _tts_mock.restore()
end)

-- ===========================================================================
-- keys
-- ===========================================================================

describe("S120 keys", function()
    it("Hard only, listed in Bot.S120_KEYS, off under TUNE_OFF", function()
        card_unit("a", "player2", "Cabra Mauler", 0, 0)
        assert.are.same({ "free_strike", "new_exposure", "claim_reach" }, Bot.S120_KEYS)
        for _, k in ipairs(Bot.S120_KEYS) do
            assert.is_true(Bot.tuned("player2", k), k)
            Bot.set_level("player2", "normal")
            assert.is_false(Bot.tuned("player2", k), k .. " at Normal")
            Bot.set_level("player2", "easy")
            assert.is_false(Bot.tuned("player2", k), k .. " at Easy")
            Bot.set_level("player2", "hard")
            off("player2", k)
            assert.is_false(Bot.tuned("player2", k), k .. " off")
            Bot.TUNE_OFF = {}
        end
    end)
end)

-- ===========================================================================
-- F: free strikes
-- ===========================================================================

describe("S120 F: an attack that changes nothing of the exposure is never vetoed", function()
    -- Q G1 R4: an Umberland Shade at 2 hp in base contact with a Knight of
    -- Astaris, the human seat Sigrith with Andravon's Protection + Divine
    -- Retribution and cards in hand, ended its activation with no action.
    -- The Shade's hit (3) is fully prevented and the Knight strikes back --
    -- but with the enemy's fresh Knights round it, the Shade dies this round
    -- anyway: the strike back takes nothing it still has. PLACED: Shade
    -- (0,0) 2 hp, Knight (0,1.6) (rim 0.1), two fresh Knights beside it.
    local function engaged_board(hp, fresh)
        card_unit("sh", "player2", "Umberland Shade", 0, 0, { health = hp })
        card_unit("kn", "player1", "Knight of Astaris", 0, 1.6, { exhausted = true })
        if fresh then
            card_unit("k2", "player1", "Knight of Astaris", 2.0, 0.6)
            card_unit("k3", "player1", "Knight of Astaris", -2.0, 0.6)
        end
        card_unit("far", "player1", "Cabra Mauler", 14, -14, { exhausted = true })
        State._legacy_effects.player1 = { "Andravon's Protection", "Divine Retribution" }
        State.players.player1.hand = { "Healing Light", "Shield of Andravos" }
    end

    it("fixture: fully prevented and struck back; free only when it dies anyway", function()
        engaged_board(2, true)
        scope(function()
            local oa = PP.opp_answers("player2")
            assert.is_true(oa.strike_back)
            assert.is_true(PP.fully_prevented("sh", "kn", "attack", oa.prevent))
            assert.is_true(PP.strikes_back("sh", "kn", "attack"))
            local x = PP.exposure("sh", State.units.sh.position)
            assert.is_true(x.survive_now < 0.5, "fixture: the Shade dies this round anyway")
            assert.is_true(PP.s120_strike_free("sh", "kn", "melee"))
            assert.is_false(PP.s120_strike_free("sh", "kn", "charge"))
        end)
    end)

    it("in contact but likely to live, the strike back is a real cost (S111 C1 stands)", function()
        engaged_board(10, false)
        scope(function()
            local x = PP.exposure("sh", State.units.sh.position)
            assert.is_true(x.survive_now >= 0.5, "fixture: it lives")
            assert.is_false(PP.s120_strike_free("sh", "kn", "melee"))
        end)
    end)

    it("a fed attack stays behind End: the end rule never fronts it", function()
        engaged_board(10, false)
        activate("sh")
        local list = menu("sh")
        local ai, ei = math.huge, math.huge
        for i, a in ipairs(list) do
            if type(a.value) == "table" and a.value.action == "attack" and ai == math.huge then
                ai = i
            end
            if a.value == "end" and ei == math.huge then
                ei = i
            end
        end
        assert.is_true(ei < math.huge, "fixture: End is on the menu")
        assert.is_true(ai > ei, "the fed attack is behind End")
    end)

    it("the doomed engaged Shade's attack ranks before End; old: behind it", function()
        engaged_board(2, true)
        activate("sh")
        local function rank(list, pred)
            for i, a in ipairs(list) do
                if pred(a) then
                    return i
                end
            end
            return math.huge
        end
        local function attack_before_end()
            local list = menu("sh")
            local ai = rank(list, function(a)
                return type(a.value) == "table" and a.value.action == "attack"
            end)
            local ei = rank(list, function(a)
                return a.value == "end"
            end)
            return ai < ei
        end
        assert.is_true(attack_before_end())
        off("player2", "free_strike")
        assert.is_false(attack_before_end(), "old: the attack went behind End")
    end)

    it("End inside an enemy's reach gives way to the attack on the menu", function()
        -- PLACED: a Deadeye Archer (0,0) with an enemy Knight that can still
        -- act 3" away (its reach covers the archer).
        card_unit("arc", "player2", "Deadeye Archer", 0, 0)
        card_unit("kn", "player1", "Knight of Astaris", 0, 4.5)
        local out = {
            { value = "end", label = "end activation" },
            { value = { action = "move", destination = { 0, 1, -3 } }, label = "move" },
            { value = { action = "attack", target_id = "kn", attack_type = "ranged" }, label = "attack kn" },
        }
        scope(function()
            assert.are.equal(3, PP.s120_end_strike("arc", out, {}))
            -- an attack opp_answers put behind End is not fronted
            assert.is_nil(PP.s120_end_strike("arc", out, { [out[3]] = true }))
            -- a top answer that is not End is left alone
            assert.is_nil(PP.s120_end_strike("arc", { out[2], out[3] }, {}))
        end)
        -- out of every reach: End stands
        State.units.kn.position = { 0, 1, 25 }
        scope(function()
            assert.is_nil(PP.s120_end_strike("arc", out, {}))
        end)
    end)
end)

-- ===========================================================================
-- N: only new exposure is forbidden
-- ===========================================================================

describe("S120 N: the joint no-go forbids only NEW exposure", function()
    it("a charge where no enemy that can still act reaches either cell goes", function()
        -- PLACED: a Knight of Astaris (0,0) and an EXHAUSTED enemy Knight 6"
        -- away; nothing else of the enemy can act. One striker on a 12-hp
        -- target is no quorum: no commit this round.
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        card_unit("ek", "player1", "Knight of Astaris", 0, 6, { exhausted = true })
        card_unit("far", "player1", "Cabra Mauler", 14, -14, { exhausted = true })
        activate("kn")
        local land = { 0, 1, 6 - 2 * R - 0.05 }
        local v = scope(function()
            local j = PP.joint("player2")
            assert.is_false(j.go, "fixture: no commit")
            return PP.commit("kn", land, "charge", "ek")
        end)
        assert.is_true(v.ok, tostring(v.reason))
        off("player2", "new_exposure")
        local v2 = scope(function()
            return PP.commit("kn", land, "charge", "ek")
        end)
        assert.is_false(v2.ok)
        assert.matches("joint", v2.reason)
    end)

    it("a charge into a reach the unit stands outside of is still refused", function()
        -- the same, but a fresh enemy Knight beside the target reaches the
        -- landing and not the charger's spot
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        card_unit("ek", "player1", "Knight of Astaris", 0, 9, { exhausted = true })
        card_unit("e2", "player1", "Knight of Astaris", 0, 17)
        card_unit("e3", "player1", "Knight of Astaris", 2, 17)
        activate("kn")
        local land = { 0, 1, 9 - 2 * R - 0.05 }
        local v = scope(function()
            local now_p = PP.reach_count("kn", land[1], land[3])
            local now_h = PP.reach_count("kn", 0, 0)
            assert.is_true(now_p > now_h, "fixture: new exposure")
            return PP.s120_charge_ok("kn", land, { survive = 0.9, gain = 1, risk = 5 }, PP.roles("kn"))
        end)
        assert.is_false(v)
    end)

    it("behind in the race the trade bar is gain >= risk at BEHIND_SURVIVE", function()
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        card_unit("ek", "player1", "Knight of Astaris", 0, 9, { exhausted = true })
        card_unit("e2", "player1", "Knight of Astaris", 0, 17)
        card_unit("e3", "player1", "Knight of Astaris", 2, 17)
        activate("kn")
        local land = { 0, 1, 9 - 2 * R - 0.05 }
        local ctx = { survive = 0.4, gain = 5, risk = 4 }
        assert.is_false(scope(function()
            return PP.s120_charge_ok("kn", land, ctx, PP.roles("kn"))
        end))
        State.players.player1.mastery = 36
        State.players.player2.mastery = 10
        assert.is_true(scope(function()
            assert.is_true(PP.race("player2").behind, "fixture: behind")
            return PP.s120_charge_ok("kn", land, ctx, PP.roles("kn"))
        end))
        -- a king never takes the loosened trade (even past its own bar)
        assert.is_false(scope(function()
            local tags = { king = true }
            return PP.s120_charge_ok("kn", land, { survive = 0.9, gain = 5, risk = 4 }, tags)
        end))
    end)

    it("a shooter's move to the cell it shoots from is the attack's own cell", function()
        -- PLACED: a Deadeye Archer (RNG 8) at (0,-3) outside a fresh Knight's
        -- reach (it stands 17" off); at (0,3.5) the Knight's charge reaches it
        -- and it shoots the Knight (rim 6.5 <= 8), likely living.
        card_unit("arc", "player2", "Deadeye Archer", 0, -3)
        card_unit("ek", "player1", "Knight of Astaris", 0, 14)
        activate("arc")
        local cell = { 0, 1, 5.5 }
        local v = scope(function()
            local now_p = PP.reach_count("arc", cell[1], cell[3])
            local now_h = PP.reach_count("arc", 0, -3)
            assert.is_true(now_p > now_h, "fixture: into this round's reach")
            return PP.commit("arc", cell, "move")
        end)
        assert.is_true(v.survive >= 0.5, "fixture: it likely lives")
        assert.is_true(v.ok, tostring(v.reason))
        off("player2", "new_exposure")
        local v2 = scope(function()
            return PP.commit("arc", cell, "move")
        end)
        assert.is_false(v2.ok)
        assert.are.equal("joint: into this round's reach", v2.reason)
    end)

    it("a cell out of range is no strike cell", function()
        card_unit("arc", "player2", "Deadeye Archer", 0, -3)
        card_unit("ek", "player1", "Knight of Astaris", 0, 14)
        activate("arc")
        assert.is_false(scope(function()
            return PP.s120_strike_cell("arc", { 0, 1, 2 }, { survive = 1 }, PP.roles("arc"))
        end))
        assert.is_true(scope(function()
            return PP.s120_strike_cell("arc", { 0, 1, 5.5 }, { survive = 1 }, PP.roles("arc"))
        end))
        -- one it likely dies at is not
        assert.is_false(scope(function()
            return PP.s120_strike_cell("arc", { 0, 1, 5.5 }, { survive = 0.3 }, PP.roles("arc"))
        end))
    end)
end)

-- ===========================================================================
-- C: claims
-- ===========================================================================

describe("S120 C: claim walks and deny walks", function()
    it("a deny walk's candidates the engine refuses for their destination spend no try", function()
        -- PLACED from the S G1 R6 board (seed 6301, read from the live game
        -- at the Herald's activation): the human's 3-hp Deadeye Archer claims
        -- husk_6, Vorendal husk_7; the Herald (flying, SPD 8) 4" rim off.
        -- Live, every candidate round husk_6 and the archer lay on a base or
        -- on the Deathshroud Mire ("destination overlaps ...", 11 of them);
        -- the 12th, engaging Vorendal at (6.75,-2.58), was legal. The spec
        -- world has no Mire: Movement.validate_move is stubbed to refuse
        -- every destination but that one the way the engine did.
        card_unit("vor", "player1", "Vorendal, the Dreadheart", 6.75, -4.75, { exhausted = true, radius = 0.89 })
        card_unit("sig", "player2", "Sigrith Andravos", 2.14, -6.89, { exhausted = true, radius = 0.89 })
        card_unit("ar5", "player1", "Deadeye Archer", 6.00, -1.00, { exhausted = true, radius = 0.59 })
        card_unit("her", "player2", "Herald of Salvation", 0.04, 0.28, { radius = 0.89 })
        card_unit("ar10", "player1", "Deadeye Archer", 4.50, -2.00, { exhausted = true, radius = 0.59, health = 3 })
        card_unit("k17", "player2", "Knight of Astaris", 2.76, -5.31, { radius = 0.59 })
        husk("husk_7", 5.3, -4.0)
        husk("husk_6", 4.065, -3.182)
        State.players.player1.mastery = 19
        State.players.player2.mastery = 19
        State.round = 6
        activate("her")
        local real = Movement.validate_move
        local calls = 0
        stub(Movement, "validate_move", function(uid, dest, opts)
            calls = calls + 1
            local x, z = dest[1] or dest.x, dest[3] or dest.z
            -- the engagement point on Vorendal's far side, as live
            if dist({ x, 0, z }, { 6.75, 0, -2.58 }) < 0.3 then
                return real(uid, dest, opts)
            end
            return { valid = false, reason = "destination overlaps obstacle Deathshroud Mire" }
        end)
        local dms = scope(function()
            return PP.deny_moves("her")
        end)
        assert.is_true(#dms >= 1, "a deny walk is found")
        assert.are.equal("vor", dms[1].claim)
        off("player2", "claim_reach")
        calls = 0
        local dms2 = scope(function()
            return PP.deny_moves("her")
        end)
        assert.are.equal(0, #dms2, "old: the refusals spent the tries")
        assert.are.equal(Bot.TUNE.LEAVE_TRIES, calls)
    end)

    it("a path refusal still spends a try", function()
        card_unit("vor", "player1", "Vorendal, the Dreadheart", 6.75, -4.75, { exhausted = true, radius = 0.89 })
        card_unit("her", "player2", "Herald of Salvation", 0.04, 0.28, { radius = 0.89 })
        husk("husk_7", 5.3, -4.0)
        activate("her")
        local calls = 0
        stub(Movement, "validate_move", function()
            calls = calls + 1
            return { valid = false, reason = "exceeds speed" }
        end)
        local dms = scope(function()
            return PP.deny_moves("her")
        end)
        assert.are.equal(0, #dms)
        assert.are.equal(Bot.TUNE.LEAVE_TRIES, calls)
    end)
end)
