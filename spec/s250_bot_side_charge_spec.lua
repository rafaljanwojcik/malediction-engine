-- S250: the bots charge with the landings a player's click-to-charge offers.
--
-- Authority. July 2026 rulebook p12, Charge: "The charging unit can slightly
-- adjust its movement along the way to avoid obstacles as long as the unit's
-- base does not leave the traced LoS trajectory." The engine judges a landing
-- by its base (decisions.md, 2026-12-15: Movement.charge_base_on_traced_line)
-- and the charge aid (Movement.charge_targets) offers a landing round the
-- target's side, or one reached by a route round a blocker, when the
-- straight-in landing is refused.
--
-- WHAT WAS WRONG. Bot.legal_actions asked Movement.charge_door_landing (the
-- straight-in landing) only, so every bot level passed on a charge a player
-- makes with one click. The bot's plans (PP.joint_feasible, PP.s186_real_strike,
-- PP.s177_takes_strike, the S187 opening) read the same straight-in landing.
--
-- WHAT THIS PINS.
--   A. a low wall under the straight-in landing: every level offers the charge
--      at the aid's own landing, the door accepts it, and the bot's answer runs
--      the charge on that target;
--   B. an enemy standing in front of the target: the same, round its side;
--   C. a straight-in landing the door accepts: the aid is never asked and the
--      landing is the straight-in one, as before;
--   D. the aid is asked at most once per (charger, target) per board, and not
--      at all for a target the per-target gate refuses;
--   E. no legal landing anywhere (a tall wall and two pens): still no charge;
--   F. the plans see the same landing (PP.joint_feasible, PP.s186_real_strike).
--
-- Every unit is a REAL CARD_DB row; positions are PLACED.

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
        health = stats.hp,
        base_radius = opts.radius or R,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

---A terrain region (kind "short": blocks movement and a landing, not sight;
---"tall": blocks both).
local function wall(guid, kind, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    Terrain.register_terrain({
        guid = guid,
        card_name = "S250 " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
        regions = { { kind = kind, polygon = poly } },
        skills = {},
    })
end

local function activate(uid)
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
end

local function charges(uid, tid)
    H.reset()
    local out = {}
    for _, a in ipairs(Bot.legal_actions(uid, { moves = false })) do
        if a.kind == "charge" and (tid == nil or a.target_id == tid) then
            table.insert(out, a)
        end
    end
    return out
end

---The charge aid's entry for `tid` (what a player's click would use).
local function aid_entry(uid, tid)
    for _, e in ipairs(Movement.charge_targets(uid)) do
        if e.target_id == tid then
            return e
        end
    end
    return nil
end

local function same_point(a, b)
    return math.abs(a[1] - b[1]) < 1e-9 and math.abs(a[3] - b[3]) < 1e-9
end

---Count the aid's per-target calls (the bot's only way into the search).
local function count_aid()
    local n = { calls = 0 }
    local real = Movement.charge_aid_landing
    stub(Movement, "charge_aid_landing", function(...)
        n.calls = n.calls + 1
        return real(...)
    end)
    return n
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
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].echo = 0
        State.players[pk].mastery = 10
    end
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot._charge_plan = nil
    PP.reset_game_state()
    Combat._die_override = nil
    Combat._die_override_persist = false
    H.reset()
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        local s = saved[i]
        s.tbl[s.key] = s.val
    end
    saved = {}
    H.reset()
    Movement.query_memo_close()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    Bot._sample_memo = nil
    Bot._charge_plan = nil
    PP.reset_game_state()
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- ===========================================================================
-- A: a low wall under the straight-in landing (the s114 C board)
-- ===========================================================================

---PLACED: a Cabra Mauler 8" from a Knight of Astaris, a low wall
---(x 6.0..6.6, |z| <= 0.3) under the straight-in landing only, a far enemy.
local function wall_board(level)
    card_unit("me", "player1", "Cabra Mauler", 0, 0)
    card_unit("tg", "player2", "Knight of Astaris", 8, 0)
    card_unit("far", "player2", "Cabra Mauler", 14, 14)
    wall("W", "short", 6.0, -0.3, 6.6, 0.3)
    Bot.set_level("player1", level or "normal")
    activate("me")
end

describe("S250 A: a low wall under the straight-in landing", function()
    it("A0. fixture: the gate passes, the straight-in landing is refused, the aid has a landing", function()
        wall_board()
        assert.is_true(Movement.validate_charge("me", "tg").valid)
        assert.is_nil((Movement.charge_door_landing("me", "tg")))
        local e = aid_entry("me", "tg")
        assert.are.equal("ok", e and e.status, tostring(e and e.reason))
        -- the aid's landing is off the straight line (round the wall's side)
        assert.is_true(math.abs(e.landing[3]) > 0.5, "z " .. tostring(e.landing[3]))
    end)

    for _, level in ipairs({ "easy", "normal", "hard" }) do
        it("A1. " .. level .. " offers the charge at the aid's own landing", function()
            wall_board(level)
            local e = aid_entry("me", "tg")
            local c = charges("me", "tg")
            assert.are.equal(1, #c)
            assert.is_true(same_point(e.landing, c[1].destination))
            -- the landing is legal: the predicate and the drag door both take it
            assert.is_true(Movement.validate_charge_destination("me", "tg", c[1].destination).valid)
            assert.is_true(Phases._charge_landing("me", "tg", c[1].destination).valid)
        end)
    end

    it("A2. the menu's answer runs the charge on that target through the drag door", function()
        wall_board("normal")
        local runs = {}
        stub(Phases, "_charge_run", function(uid, target_id, dest)
            runs[#runs + 1] = { uid = uid, target_id = target_id, dest = dest }
        end)
        H.reset()
        local d = {
            type = "action_choose_action",
            player_key = "player1",
            context = { unit_id = "me", ap = State.current_activation.ap },
        }
        local value = nil
        for _, a in ipairs(Bot.action_answers(d)) do
            if a.label == "charge tg" then
                value = a.value
            end
        end
        assert.is_table(value, "the menu holds 'charge tg'")
        Phases._action_execute(value)
        assert.are.equal(1, #runs)
        assert.are.equal("tg", runs[1].target_id)
        assert.is_true(same_point(value.destination, runs[1].dest))
    end)
end)

-- ===========================================================================
-- B: an enemy in front of the target
-- ===========================================================================

describe("S250 B: an enemy standing in front of the target", function()
    ---PLACED: an Abyssal Hybrid (0.5" base) 0.4" off the line just in front of
    ---the Knight, over both straight-in landings (contact and the reach stop).
    local function board(level)
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        card_unit("b", "player2", "Abyssal Hybrid", 6.5, 0.4, { radius = 0.5 })
        Bot.set_level("player1", level or "normal")
        activate("me")
    end

    it("B1. fixture: the straight-in landing is refused, the aid lands round the free side", function()
        board()
        assert.is_true(Movement.validate_charge("me", "tg").valid)
        assert.is_nil((Movement.charge_door_landing("me", "tg")))
        local e = aid_entry("me", "tg")
        assert.are.equal("ok", e and e.status, tostring(e and e.reason))
        assert.is_true(e.landing[3] < -0.5, "the side away from the blocker: z " .. tostring(e.landing[3]))
    end)

    for _, level in ipairs({ "easy", "normal", "hard" }) do
        it("B2. " .. level .. " offers the charge on the Knight at the aid's landing", function()
            board(level)
            local e = aid_entry("me", "tg")
            local c = charges("me", "tg")
            assert.are.equal(1, #c)
            assert.is_true(same_point(e.landing, c[1].destination))
            assert.is_true(Phases.charge_landing_accepts("me", "tg", c[1].destination))
        end)
    end
end)

-- ===========================================================================
-- C: the straight-in landing stands
-- ===========================================================================

describe("S250 C: a straight-in landing the door accepts", function()
    it("C1. is offered as before and the aid is never asked", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        Bot.set_level("player1", "hard")
        activate("me")
        local n = count_aid()
        local c = charges("me", "tg")
        assert.are.equal(1, #c)
        assert.is_true(same_point(Movement.charge_door_landing("me", "tg"), c[1].destination))
        assert.are.equal(0, n.calls)
    end)
end)

-- ===========================================================================
-- D: the cost bound
-- ===========================================================================

describe("S250 D: the aid is asked once per charger and target per board", function()
    it("D1. twice in one query memo: one search; the board changes: searched again", function()
        wall_board("normal")
        local want = aid_entry("me", "tg").landing
        local n = count_aid()
        H.reset()
        -- (no H.reset below: it closes the query memo)
        local function count_tg()
            local k = 0
            for _, a in ipairs(Bot.legal_actions("me", { moves = false })) do
                if a.kind == "charge" and a.target_id == "tg" then
                    k = k + 1
                end
            end
            return k
        end
        assert.is_true(Movement.query_memo_open())
        assert.are.equal(1, count_tg())
        assert.are.equal(1, count_tg())
        local l1 = Bot.charge_landing("me", "tg")
        local l2 = Bot.charge_landing("me", "tg")
        assert.is_true(same_point(l1, want))
        assert.is_true(same_point(l2, want))
        assert.are_not.equal(l1, l2, "each read gets its own table, never the memo's")
        assert.are.equal(1, n.calls, "one search for two enumerations and two plan reads")
        -- the far enemy steps: another board
        State.units.far.position = { 13, 1, 14 }
        assert.are.equal(1, count_tg())
        assert.are.equal(2, n.calls)
        Movement.query_memo_close()
    end)

    it("D2. a target the per-target gate refuses never reaches the aid", function()
        wall_board("normal")
        -- the far enemy is out of charge range: refused by the gate
        assert.is_false(Movement.validate_charge("me", "far").valid)
        local asked = {}
        local real = Movement.charge_aid_landing
        stub(Movement, "charge_aid_landing", function(uid, tid)
            asked[tid] = true
            return real(uid, tid)
        end)
        charges("me")
        assert.is_true(asked.tg == true)
        assert.is_nil(asked.far)
    end)
end)

-- ===========================================================================
-- E: no legal landing at all
-- ===========================================================================

describe("S250 E: no landing keeps the base on a traced line", function()
    ---PLACED (the s91 round 2 board with its pens, real units): a thin TALL
    ---wall in the last inch before the target and two low walls either side
    ---of the lane, so no landing has line of effect and stays in the corridor.
    local function pens_board(level)
        card_unit("me", "player1", "Boneclaw Raider", 0, 0)
        card_unit("tg", "player2", "Boneclaw Raider", 8, 0)
        wall("wall", "tall", 6.9, -0.55, 7.15, 0.55)
        wall("pen1", "short", 4.9, 0.8, 7.15, 2.3)
        wall("pen2", "short", 4.9, -2.3, 7.15, -0.8)
        Bot.set_level("player1", level or "normal")
        activate("me")
    end

    for _, level in ipairs({ "easy", "normal", "hard" }) do
        it("E1. " .. level .. " offers no charge (the aid has none either)", function()
            pens_board(level)
            assert.is_true(Movement.validate_charge("me", "tg").valid, "fixture: the charge is declared")
            local e = aid_entry("me", "tg")
            assert.are.equal("blocked", e and e.status)
            assert.are.equal(0, #charges("me", "tg"))
        end)
    end
end)

-- ===========================================================================
-- F: the plans read the same landing
-- ===========================================================================

describe("S250 F: the bot's plans see the side landing", function()
    it("F1. Bot.charge_landing: the straight-in landing, else the aid's", function()
        wall_board("hard")
        local e = aid_entry("me", "tg")
        local land, side = Bot.charge_landing("me", "tg")
        assert.is_true(same_point(e.landing, land))
        assert.is_true(side)
    end)

    it("F0. Bot.SIDE_CHARGES = false: the straight-in landing only, as before S250", function()
        wall_board("normal")
        stub(Bot, "SIDE_CHARGES", false)
        local n = count_aid()
        assert.are.equal(0, #charges("me", "tg"))
        assert.is_nil((Bot.charge_landing("me", "tg")))
        assert.are.equal(0, n.calls)
    end)

    it("F2. PP.joint_feasible keeps a member whose charge lands round the side", function()
        wall_board("hard")
        local f = { members = { "me" }, lines = { me = { kind = "charge" } }, target = "tg" }
        assert.are.equal(f, PP.joint_feasible(f))
    end)

    it("F4. PP.s177_takes_strike counts that charge (the unit order's 'will strike')", function()
        wall_board("hard")
        H.reset()
        assert.is_true(H.scope(function()
            return PP.s177_takes_strike("me")
        end))
    end)

    it("F3. PP.s186_real_strike counts that charge", function()
        wall_board("hard")
        Bot.TUNE_OFF.player1 = { role_charge = true }
        H.reset()
        assert.is_true(PP.s186_real_strike("me", "tg", "charge"))
    end)
end)
