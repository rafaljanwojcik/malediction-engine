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

-- ===========================================================================
-- S250 fix round (independent review): G the cheap pre-check, H the budget,
-- I Frenzied plan reads, J the memo closes with the query memo, K the agent
-- view's menu without the aid.
-- ===========================================================================

---PLACED (the review's crowded board): 5 Cabra Maulers against 5 Knights of
---Astaris with 4 Maulers behind them; o3 active (hard vs hard).
local function crowd_board()
    for i, z in ipairs({ -6, -3, 0, 3, 6 }) do
        card_unit("o" .. i, "player1", "Cabra Mauler", 1, z)
    end
    for i, z in ipairs({ -6, -3, 0, 3, 6 }) do
        card_unit("f" .. i, "player2", "Knight of Astaris", 6.5, z + 0.3)
    end
    for i, z in ipairs({ -4.5, -1.5, 1.5, 4.5 }) do
        card_unit("b" .. i, "player2", "Cabra Mauler", 9, z)
    end
    Bot.set_level("player1", "hard")
    Bot.set_level("player2", "hard")
    activate("o3")
end

---For every (player1 unit, player2 unit) pair whose straight-in landing the
---door refuses: the pre-check's refusal implies the full searches' (the aid's
---and the Frenzied one's). Returns the counts.
local function precheck_sound()
    local n = { pairs = 0, refused = 0, found = 0 }
    local own, foe = {}, {}
    for id, u in pairs(State.units) do
        table.insert(u.owner == "player1" and own or foe, id)
    end
    table.sort(own)
    table.sort(foe)
    for _, uid in ipairs(own) do
        for _, tid in ipairs(foe) do
            if not Movement.charge_door_landing(uid, tid) then
                n.pairs = n.pairs + 1
                local open = Movement.charge_ring_open(uid, tid)
                local okq, ok, aid = Movement.pure_query(Movement.charge_aid_landing, uid, tid)
                local oka, any = Movement.pure_query(Movement.charge_door_landing_any, uid, tid)
                local found_aid = okq and ok and type(aid) == "table"
                local found_any = oka and type(any) == "table"
                if found_aid or found_any then
                    n.found = n.found + 1
                end
                if not open then
                    n.refused = n.refused + 1
                    assert.is_false(
                        found_aid,
                        "the pre-check refused " .. uid .. ">" .. tid .. ", the aid found a landing"
                    )
                    assert.is_false(
                        found_any,
                        "the pre-check refused " .. uid .. ">" .. tid .. ", the any search found one"
                    )
                end
            end
        end
    end
    return n
end

---PLACED: the Knight at (8, 0) ringed by eight enemy Maulers 1.55" out (every
---point of the search round it lands on a base), the charger 8" away.
local function ringed_board()
    card_unit("me", "player1", "Cabra Mauler", 0, 0)
    card_unit("tg", "player2", "Knight of Astaris", 8, 0)
    for k = 0, 7 do
        local a = 2 * math.pi * k / 8
        card_unit("r" .. k, "player2", "Cabra Mauler", 8 + 1.55 * math.cos(a), 1.55 * math.sin(a))
    end
end

---PLACED: the Knight at (8, 0) standing in a square hole of low walls (a
---band 1" to 3.5" out from its centre): every point of the search round it puts
---the base on a wall, while the walls (short) block no line of sight, so the
---per-target gate passes.
local function moat_board()
    card_unit("me", "player1", "Cabra Mauler", 0, 0)
    card_unit("tg", "player2", "Knight of Astaris", 8, 0)
    wall("M1", "short", 9.0, -3.5, 11.5, 3.5)
    wall("M2", "short", 4.5, -3.5, 7.0, 3.5)
    wall("M3", "short", 7.0, 1.0, 9.0, 3.5)
    wall("M4", "short", 7.0, -3.5, 9.0, -1.0)
end

---A fresh board between the boards of one case.
local function fresh()
    State.init()
    Terrain.reset()
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.round = 3
end

describe("S250 G: the charge aid's cheap pre-check never refuses a pair the search accepts", function()
    it("G1. the S250 boards (wall, blocker, pens), the crowded board and a ringed target", function()
        local total = { pairs = 0, refused = 0, found = 0 }
        local function add(n)
            for k, v in pairs(n) do
                total[k] = total[k] + v
            end
        end
        wall_board("normal")
        add(precheck_sound())
        fresh()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        card_unit("b", "player2", "Abyssal Hybrid", 6.5, 0.4, { radius = 0.5 })
        add(precheck_sound())
        fresh()
        card_unit("me", "player1", "Boneclaw Raider", 0, 0)
        card_unit("tg", "player2", "Boneclaw Raider", 8, 0)
        wall("wall", "tall", 6.9, -0.55, 7.15, 0.55)
        wall("pen1", "short", 4.9, 0.8, 7.15, 2.3)
        wall("pen2", "short", 4.9, -2.3, 7.15, -0.8)
        add(precheck_sound())
        fresh()
        crowd_board()
        add(precheck_sound())
        fresh()
        ringed_board()
        local ringed = precheck_sound()
        add(ringed)
        assert.is_true(ringed.refused >= 1, "fixture: the ringed Knight is refused by the pre-check")
        fresh()
        moat_board()
        local moat = precheck_sound()
        add(moat)
        assert.is_true(moat.refused >= 1, "fixture: the Knight in the hole is refused by the pre-check")
        assert.is_true(total.found >= 3, "fixture: landings found on these boards: " .. total.found)
        assert.is_true(total.refused >= 3, "fixture: pre-check refusals: " .. total.refused)
    end)

    it("G2. a grid of blocker positions in front of and round the target, and a low wall round it", function()
        local total = { pairs = 0, refused = 0, found = 0 }
        for _, bx in ipairs({ 5.5, 6.5, 7.5, 9.5, 10.5 }) do
            for _, bz in ipairs({ -1.5, -0.75, 0, 0.75, 1.5 }) do
                for _, terrain in ipairs({ false, true }) do
                    fresh()
                    card_unit("me", "player1", "Cabra Mauler", 0, 0)
                    card_unit("tg", "player2", "Knight of Astaris", 8, 0)
                    card_unit("bk", "player2", "Cabra Mauler", bx, bz)
                    card_unit("bk2", "player2", "Abyssal Hybrid", 8 - (bx - 8), -bz, { radius = 0.5 })
                    if terrain then
                        -- a low wall across the far side and one flank of the target
                        wall("W1", "short", 9.6, -2.6, 10.4, 2.6)
                        wall("W2", "short", 6.0, 1.6, 10.4, 2.6)
                    end
                    local n = precheck_sound()
                    for k, v in pairs(n) do
                        total[k] = total[k] + v
                    end
                end
            end
        end
        assert.is_true(total.pairs >= 50, "fixture: pairs tried " .. total.pairs)
        -- (the pre-check's refusals are pinned in G1: one blocker never covers every point)
        assert.is_true(total.found >= 10, "fixture: landings found " .. total.found)
    end)

    it("G3. Bot.charge_landing does not run the full search on a pair the pre-check refuses", function()
        moat_board()
        activate("me")
        assert.is_true(Movement.validate_charge("me", "tg").valid, "fixture: the gate passes")
        assert.is_nil((Movement.charge_door_landing("me", "tg")), "fixture: the straight-in is refused")
        assert.is_false(Movement.charge_ring_open("me", "tg"))
        local n = count_aid()
        assert.is_nil((Bot.charge_landing("me", "tg")))
        assert.are.equal(0, n.calls)
    end)
end)

-- ===========================================================================
-- H: the budget for reads made for units that are not active
-- ===========================================================================

---Count the full searches by charger (the aid, and the Frenzied search when
---Bot.charge_landing asks it through Movement.pure_query).
local function count_by_unit()
    local by = {}
    local real = Movement.charge_aid_landing
    stub(Movement, "charge_aid_landing", function(uid, ...)
        by[uid] = (by[uid] or 0) + 1
        return real(uid, ...)
    end)
    return by
end

describe("S250 G (clause 3b): the pre-check reads the traced-line geometry", function()
    it("G4. a ring member whose free points are all off every traced line is refused", function()
        ringed_board()
        -- r0 stands on the far side of the Knight: some points round it are clear of every base and wall
        local cands, y, ru = Movement._charge_ring_candidates("me", "r0", Movement._charge_ring_gaps("me"))
        local free = 0
        for _, q in ipairs(cands) do
            local p = { q[1], y, q[2] }
            if not Movement.position_blocked_by_model(p, ru, { me = true }) and Movement.base_in_bounds(p, ru) then
                free = free + 1
            end
        end
        assert.is_true(free > 0, "fixture: free points round r0")
        -- ... and every one of them is off the traced lines (clause 3b's geometry)
        assert.is_false(Movement.charge_ring_open("me", "r0"))
        local okq, ok, aid = Movement.pure_query(Movement.charge_aid_landing, "me", "r0")
        assert.is_false(okq and ok and type(aid) == "table", "the search agrees")
    end)
end)

describe("S250 G (clauses 0 and 1): the pre-check reads the table edge", function()
    it('G5. a strip of a table 2" deep: every point round the target is off the table or on the wall', function()
        stub(Config, "BATTLEFIELD_BOUNDS", { min_x = -15, max_x = 15, min_z = -1, max_z = 1 })
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        -- a thin low wall on the centre line under both straight-in landings
        wall("W", "short", 5.0, -0.05, 7.3, 0.05)
        assert.is_true(Movement.validate_charge("me", "tg").valid, "fixture: the gate passes")
        assert.is_nil((Movement.charge_door_landing("me", "tg")), "fixture: the straight-in is refused")
        assert.is_false(Movement.charge_ring_open("me", "tg"))
        local okq, ok, aid = Movement.pure_query(Movement.charge_aid_landing, "me", "tg")
        assert.is_false(okq and ok and type(aid) == "table", "the search agrees")
    end)
end)

describe("S250 H: at most Bot.SIDE_AID_BUDGET full searches per board for units that are not active", function()
    it("H1. the crowded board: one decision of o3 stays within the budget plus o3's own targets", function()
        crowd_board()
        local by = count_by_unit()
        H.reset()
        local d = {
            type = "action_choose_action",
            player_key = "player1",
            context = { unit_id = "o3", ap = State.current_activation.ap },
        }
        local ans = Bot.decision_answers(d)
        assert.is_true(#ans > 0)
        local others, own = 0, by.o3 or 0
        for uid, k in pairs(by) do
            if uid ~= "o3" then
                others = others + k
            end
        end
        assert.is_true(others <= Bot.SIDE_AID_BUDGET, "searches for units not active: " .. others)
        assert.is_true(own <= 9, "o3's own: " .. own)
    end)

    it(
        "H2. a budget of 1: the second follower's read is the straight-in answer; the board changes: a new budget",
        function()
            -- two followers, each with only a side landing on the Knight (the wall board twice, mirrored)
            card_unit("m1", "player1", "Cabra Mauler", 0, 0)
            card_unit("m2", "player1", "Cabra Mauler", 16, 0)
            card_unit("tg", "player2", "Knight of Astaris", 8, 0)
            card_unit("act", "player1", "Cabra Mauler", -12, -12)
            wall("W", "short", 6.0, -0.3, 6.6, 0.3)
            wall("W2", "short", 9.4, -0.3, 10.0, 0.3)
            Bot.set_level("player1", "hard")
            activate("act")
            assert.is_nil((Movement.charge_door_landing("m1", "tg")), "fixture: m1's straight-in is refused")
            assert.is_nil((Movement.charge_door_landing("m2", "tg")), "fixture: m2's straight-in is refused")
            stub(Bot, "SIDE_AID_BUDGET", 1)
            local by = count_by_unit()
            assert.is_true(Movement.query_memo_open())
            local l1 = Bot.charge_landing("m1", "tg")
            local l2 = Bot.charge_landing("m2", "tg")
            assert.is_table(l1, "the first read is searched")
            assert.is_nil(l2, "the budget is spent: straight-in only")
            assert.are.equal(1, by.m1)
            assert.is_nil(by.m2)
            -- the first read is remembered (free), the second still capped
            assert.is_table((Bot.charge_landing("m1", "tg")))
            assert.is_nil((Bot.charge_landing("m2", "tg")))
            -- the board changes: the budget starts again
            State.units.act.position = { -12, 1, -11 }
            assert.is_table((Bot.charge_landing("m2", "tg")))
            assert.are.equal(1, by.m2)
            Bot._query_close()
        end
    )

    it("H3. the active unit's own menu offers its side charge with the budget already spent", function()
        wall_board("normal")
        stub(Bot, "SIDE_AID_BUDGET", 0)
        H.reset()
        assert.is_true(Movement.query_memo_open())
        -- a read for another unit opens the board's budget, spent at 0
        card_unit("o2", "player1", "Cabra Mauler", 0, 3)
        Bot.charge_landing("o2", "tg")
        local c = {}
        for _, a in ipairs(Bot.legal_actions("me", { moves = false })) do
            if a.kind == "charge" and a.target_id == "tg" then
                c[#c + 1] = a
            end
        end
        assert.are.equal(1, #c)
        assert.is_true(c[1].side)
        assert.is_table((Bot.charge_landing("me", "tg")), "the active unit's plan read is not capped either")
        Bot._query_close()
    end)
end)

-- ===========================================================================
-- I: a Frenzied unit's plan read is the set its menu reads
-- ===========================================================================

describe("S250 I: a Frenzied follower's plan read uses charge_door_landing_any", function()
    ---PLACED: the wall board with a Paxos Gorehorn (Frenzied) as the follower,
    ---no unit active (the unit order's reads). The click's own check (charge_landing_accepts) is
    ---made to refuse every landing, so the follower's only landing is the one
    ---a compelled unit's menu reads (Movement.charge_door_landing_any).
    local function board(card)
        card_unit("fz", "player1", card, 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        card_unit("act", "player1", "Cabra Mauler", -12, -12)
        wall("W", "short", 6.0, -0.3, 6.6, 0.3)
        Bot.set_level("player1", "hard")
        -- (no activation: the unit order's reads; a Frenzied ally must activate first)
        State.current_activation = nil
        Engagement.update()
        stub(Phases, "charge_landing_accepts", function()
            return false
        end)
        assert.is_nil((Movement.charge_door_landing("fz", "tg")), "fixture: the straight-in is refused")
        assert.is_table((Movement.charge_door_landing_any("fz", "tg")), "fixture: the any search lands")
    end

    it("I1. Bot.charge_landing, PP.joint_feasible and PP.s186_real_strike count it", function()
        board("Paxos Gorehorn")
        assert.is_table((Bot.charge_landing("fz", "tg")))
        local f = { members = { "fz" }, lines = { fz = { kind = "charge" } }, target = "tg" }
        assert.are.equal(f, PP.joint_feasible(f))
        Bot.TUNE_OFF.player1 = { role_charge = true }
        H.reset()
        assert.is_true(PP.s186_real_strike("fz", "tg", "charge"))
    end)

    it("I2. control: a follower without Frenzied has no landing there", function()
        board("Cabra Mauler")
        assert.is_nil((Bot.charge_landing("fz", "tg")))
    end)
end)

-- ===========================================================================
-- J / K: the memo goes with the query memo; the agent view's menu
-- ===========================================================================

describe("S250 J: the aid's answers go when the bot closes its query memo", function()
    it("J1. after Bot.legal_actions, Bot.unit_order and Bot.decision_answers no answer is kept", function()
        wall_board("normal")
        H.reset()
        Bot.legal_actions("me", { moves = false })
        assert.is_nil(Bot._side_memo, "legal_actions")
        Bot.charge_landing("me", "tg")
        assert.is_nil(Bot._side_memo, "no memo open: nothing kept")
        local d = {
            type = "action_choose_action",
            player_key = "player1",
            context = { unit_id = "me", ap = State.current_activation.ap },
        }
        Bot.decision_answers(d)
        assert.is_nil(Bot._side_memo, "decision_answers")
        State.current_activation = nil
        Bot.unit_order("player1")
        assert.is_nil(Bot._side_memo, "unit_order")
    end)
end)

describe("S250 K: Bot.legal_actions { side = false }", function()
    it("K1. reads the straight-in landing only and never asks the aid", function()
        wall_board("normal")
        local n = count_aid()
        H.reset()
        local c = 0
        for _, a in ipairs(Bot.legal_actions("me", { moves = false, side = false })) do
            if a.kind == "charge" then
                c = c + 1
            end
        end
        assert.are.equal(0, c)
        assert.are.equal(0, n.calls)
        assert.are.equal(1, #charges("me", "tg"), "without the option the side charge is there")
    end)
end)
