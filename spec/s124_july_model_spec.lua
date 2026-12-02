-- S124 (phase 3L step 15): the bot's model aligned to the engine's July 2026
-- rules (S121) and the owner's rulings (S123), Boosting routing, and the
-- step-14 cases.
--
--   G   key "loe_engage": engagement, "nearby" and claim contests need line
--       of effect at the HYPOTHETICAL cell (July 2026 RB p11 "Nearby enemy
--       units (within 1") and line of effect (LoE) are considered engaged in
--       melee combat."; p27 "Nearby: Within 1" and in LoE.")
--   H   key "heal_reach": Heal reaches max(1", RNG) -- SKILL_DB "An ally
--       nearby or within RNG" (Sigrith 1", a Priest 6")
--   B   key "boost_route": a cell ON a Boosting piece when the goal is then
--       within the next move's SPD + 2 and from no other point (FAQ July
--       2026 p16: entering mid-move gives nothing; RB p17: "+2 on its next
--       move")
--   O   key "overwatch_price": a move ending in a refreshed holder's band
--       takes its +2 POW attack
--   K   key "king_stay": a king's least-bad move never steps into contact
--   C   key "carrier_contest": a relic carrier contests a husk (rulebook 12
--       "No enemies are nearby the husk") when its expected loss is under
--       the stake
--   I   key "idle_advance": an idle unit contests a husk an enemy reaches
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

---A tall rectangle (the s100 route spec's rock: a real region polygon).
local function rock(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "S124 Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

---A square Boosting piece with no regions (the s104 fixture).
local function boosting(guid, cx, cz, half)
    Terrain.register_terrain({
        guid = guid,
        card_name = "S124 Boost " .. guid,
        position = { cx, 0, cz },
        radius = half,
        regions = {},
        skills = { { name = "Boosting", level = 1 } },
    })
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1, z }, active = true }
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

describe("S124 keys", function()
    it("Hard only, listed in Bot.S124_KEYS, off under TUNE_OFF", function()
        card_unit("a", "player2", "Cabra Mauler", 0, 0)
        assert.are.same({
            "loe_engage",
            "heal_reach",
            "cost_mastery",
            "boost_route",
            "king_stay",
            "overwatch_price",
            "idle_advance",
            "bid_behind",
            "carrier_contest",
            "deny_tether",
            "entrap_return",
            "impulse_paid",
            "frenzied_cast",
            "sm_no_charge",
            "arms_unengaged",
        }, Bot.S124_KEYS)
        for _, k in ipairs(Bot.S124_KEYS) do
            assert.is_true(Bot.tuned("player2", k), k)
            -- S127 (amended): sm_no_charge and arms_unengaged are LEGALITY
            -- keys (Bot.RULE_KEYS), on at every level -- FAQ July 2026 SINGLE
            -- MINDED p30 "Can a unit with this ability perform actions that
            -- are not attack or move (such as a charge or a shift)? A: No.";
            -- CALL TO ARMS p17 "Can this spell equip an item to a unit that is
            -- engaged? A: No." (spec/s127_legality_spec.lua).
            local lower = not Bot.RULE_KEYS[k]
            Bot.set_level("player2", "normal")
            assert.are.equal(not lower, Bot.tuned("player2", k), k .. " at Normal")
            Bot.set_level("player2", "easy")
            assert.are.equal(not lower, Bot.tuned("player2", k), k .. " at Easy")
            Bot.set_level("player2", "hard")
            off("player2", k)
            assert.is_false(Bot.tuned("player2", k), k .. " off")
            Bot.TUNE_OFF = {}
        end
    end)
end)

-- ===========================================================================
-- G: engagement and "nearby" need line of effect
-- ===========================================================================

describe("S124 G: engagement across a tall wall", function()
    -- PLACED: an enemy Knight of Astaris (0, 0); the bot's Cabra Mauler
    -- activating at (0, 5); a tall wall (x -3..3, z 0.9..1.1) between the
    -- Knight and the cell (0, 2) -- rim 0.5" from the Knight.
    local p = { 0, 1, 2 }
    local function wall_board()
        card_unit("k", "player1", "Knight of Astaris", 0, 0)
        card_unit("m", "player2", "Cabra Mauler", 0, 5)
        rock("wall", -3, 0.9, 3, 1.1)
        activate("m")
    end

    it("fixture: the cell is within 1 inch of the Knight, and the engine says not engaged", function()
        wall_board()
        assert.is_true(Movement.rim_distance_position("k", p, R) <= 1)
        assert.is_false(Movement.unit_point_in_loe("k", p, R))
        -- the engine's own pair read, with the Mauler standing there
        State.units.m.position = { 0, 1, 2 }
        assert.is_false(Movement.is_nearby("k", "m"))
        State.units.m.position = { 0, 1, 5 }
    end)

    it("the bot's end-cell read is the engine's: not engaged; old: engaged", function()
        wall_board()
        assert.is_false(Bot._within_pos_dist("k", p, Config.ENGAGEMENT_RANGE or 1, R))
        off("player2", "loe_engage")
        assert.is_true(Bot._within_pos_dist("k", p, Config.ENGAGEMENT_RANGE or 1, R))
    end)

    it("without the wall the cell is engaged either way", function()
        card_unit("k", "player1", "Knight of Astaris", 0, 0)
        card_unit("m", "player2", "Cabra Mauler", 0, 5)
        activate("m")
        assert.is_true(Bot._within_pos_dist("k", p, Config.ENGAGEMENT_RANGE or 1, R))
    end)

    it("PP.near: the Knight is not in contact of the cell across the wall", function()
        wall_board()
        local rec = scope(function()
            return PP.snapshot().by_uid.k
        end)
        assert.is_false(PP.near(rec, 0, 2, R, 1))
        off("player2", "loe_engage")
        assert.is_true(PP.near(rec, 0, 2, R, 1))
    end)

    it("the Knight's contact line across the wall needs a move (no 'c2' standing line)", function()
        wall_board()
        local t = scope(function()
            return PP.threats("player2", p, R, { defender_uid = "m" })
        end)
        for _, l in ipairs(t.now) do
            if l.uid == "k" then
                assert.is_true(l.moves >= 1, "it must walk round the wall")
            end
        end
        off("player2", "loe_engage")
        local t0 = scope(function()
            return PP.threats("player2", p, R, { defender_uid = "m" })
        end)
        local standing = false
        for _, l in ipairs(t0.now) do
            if l.uid == "k" and l.moves == 0 then
                standing = true
            end
        end
        assert.is_true(standing, "old: a standing contact line")
    end)
end)

describe("S124 G: a husk across a wall is not contested", function()
    -- PLACED: a husk (0, 1.6); an enemy Knight (0, 0), rim 0.45" from it
    -- across a tall wall (z 0.9..1.1); the bot's Cabra Mauler at (0, 2.9),
    -- rim 0.15" from the husk on the open side (rim 1.4" from the Knight).
    local function board()
        husk("h", 0, 1.6)
        card_unit("k", "player1", "Knight of Astaris", 0, 0)
        card_unit("m", "player2", "Cabra Mauler", 0, 2.9)
        rock("wall", -3, 0.9, 3, 1.1)
        activate("m")
    end

    it("the claim stands for the bot; old: contested", function()
        board()
        local on = scope(function()
            return PP.husk_stakes("m", State.units.m.position)
        end)
        assert.is_true(on.claim)
        off("player2", "loe_engage")
        local old = scope(function()
            return PP.husk_stakes("m", State.units.m.position)
        end)
        assert.is_false(old.claim)
    end)

    it("an enemy 2.85 inches off the husk on the open side does not contest either", function()
        husk("h", 0, 1.6)
        card_unit("k", "player1", "Knight of Astaris", 4, 1.6)
        card_unit("m", "player2", "Cabra Mauler", 0, 2.9)
        activate("m")
        assert.is_true(scope(function()
            return PP.husk_stakes("m", State.units.m.position)
        end).claim)
    end)

    it("the engine agrees: the Mauler may claim", function()
        board()
        local c = Endgame.can_claim_relic("m", "h")
        assert.is_true(c.valid, tostring(c.reason))
    end)
end)

-- ===========================================================================
-- H: the Heal's reach
-- ===========================================================================

describe("S124 H: Heal reaches max(1 inch, RNG)", function()
    it("Sigrith (RNG 0) heals at 1 inch, a Valcarist Priest (RNG 6) at 6", function()
        card_unit("s", "player2", "Sigrith Andravos", 0, 0)
        card_unit("p", "player2", "Valcarist Priest", 5, 0)
        card_unit("x", "player2", "Cabra Mauler", 10, 0)
        assert.are.equal(1, PP.heal_reach("s"))
        assert.are.equal(6, PP.heal_reach("p"))
        assert.is_nil(PP.heal_reach("x"))
    end)

    it("the engine's picker agrees: an ally 2 inches from Sigrith is no Heal target", function()
        card_unit("s", "player2", "Sigrith Andravos", 0, 0)
        card_unit("a", "player2", "Cabra Mauler", 0, 2 * R + 2, { health = 5 })
        card_unit("b", "player2", "Cabra Mauler", 2 * R + 0.5, 0, { health = 5 })
        activate("s")
        assert.is_false(APSkills.is_valid_target("s", "Heal", "a"))
        assert.is_true(APSkills.is_valid_target("s", "Heal", "b"))
    end)
end)

-- ===========================================================================
-- B: Boosting routing
-- ===========================================================================

describe("S124 B: a husk reachable only from the Boosting piece", function()
    -- PLACED: the bot's Cabra Mauler (SPD 6, base 0.75") at (0, 0), a husk
    -- 15" ahead at (0, 15); a Boosting piece (x 0.8..2.8, z 4.5..6.5) just
    -- off the straight line. The straight 6" point (0, 6) misses the piece
    -- by 0.05" and leaves the husk 7.35" past the halo stop (> SPD 6); the
    -- 15-degree point (1.55, 5.80) is ON the piece and leaves 7.68" (<= 8).
    local function board()
        card_unit("m", "player2", "Cabra Mauler", 0, 0)
        card_unit("far", "player1", "Cabra Mauler", 14, -14, { exhausted = true })
        husk("h", 0, 15)
        boosting("b", 1.8, 5.5, 1.0)
        activate("m")
    end

    local function goal()
        return { position = State.husks.h.position, radius = 0.4, kind = "husk", id = "h" }
    end

    local function first()
        Bot._sample_memo = nil
        return scope(function()
            return Bot.sample_moves("m", goal())[1]
        end)
    end

    it("fixture: the engine reads +2 SPD only for a move that STARTS on the piece", function()
        board()
        assert.are.equal(6, Combat.effective_stat("m", "spd"))
        State.units.m.position = { 1.55, 1, 5.8 }
        assert.are.equal(8, Combat.effective_stat("m", "spd"))
        -- the second move from the piece really runs 7.7"
        local v = Movement.validate_move("m", { 1.55, 1, 5.8 + 7.7 })
        assert.is_true(v.valid, tostring(v.reason))
        State.units.m.position = { 0, 1, 6 }
        assert.are.equal(6, Combat.effective_stat("m", "spd"))
        assert.is_false(Movement.validate_move("m", { 0, 1, 6 + 7.7 }).valid)
    end)

    it("the first point is the cell on the piece; old: the straight point", function()
        board()
        local on = first()
        assert.is_true(Bot._on_boost(Bot._boost_pieces(), on.destination, R), "on the piece")
        assert.are.equal(2, on.boost_credit)
        off("player2", "boost_route")
        local old = first()
        assert.is_false(Bot._on_boost(Bot._boost_pieces(), old.destination, R))
        assert.is_nil(old.boost_credit)
    end)

    it("the menu ranking takes the piece cell first", function()
        board()
        local ranked = scope(function()
            return PP.rank_moves("m", PP.moves_to("m", goal()), State.current_activation.ap)
        end)
        assert.is_true(#ranked > 0)
        assert.is_true(Bot._on_boost(Bot._boost_pieces(), ranked[1].destination, R))
    end)
end)

describe("S124 B: the piece is not worth the detour", function()
    -- PLACED: the same piece; the husk only 13" ahead -- the straight point
    -- leaves 5.35" (<= SPD 6): reached next move without the piece.
    it("no cell is boosted and the straight point stays first", function()
        card_unit("m", "player2", "Cabra Mauler", 0, 0)
        card_unit("far", "player1", "Cabra Mauler", 14, -14, { exhausted = true })
        husk("h", 0, 13)
        boosting("b", 1.8, 5.5, 1.0)
        activate("m")
        Bot._sample_memo = nil
        local list = scope(function()
            return Bot.sample_moves("m", { position = State.husks.h.position, radius = 0.4, kind = "husk", id = "h" })
        end)
        for _, m in ipairs(list) do
            assert.is_nil(m.boost_credit)
        end
        assert.is_false(Bot._on_boost(Bot._boost_pieces(), list[1].destination, R))
    end)

    it("a move that only passes over the piece gets nothing", function()
        -- PLACED: the piece ON the line (z 2..4); every 6" point ends past it.
        card_unit("m", "player2", "Cabra Mauler", 0, 0)
        card_unit("far", "player1", "Cabra Mauler", 14, -14, { exhausted = true })
        husk("h", 0, 15)
        boosting("b", 0, 3, 1.0)
        activate("m")
        Bot._sample_memo = nil
        local list = scope(function()
            return Bot.sample_moves("m", { position = State.husks.h.position, radius = 0.4, kind = "husk", id = "h" })
        end)
        assert.is_true(#list > 0)
        for _, m in ipairs(list) do
            assert.is_nil(m.boost_credit)
        end
    end)
end)

-- ===========================================================================
-- O: Overwatch priced on the move's end cell
-- ===========================================================================

describe("S124 O: a move into an Overwatch band", function()
    -- PLACED: an enemy Arcane Sentinel (Overwatch 2, RNG 10, refreshed) at
    -- (0, 0); the bot's Cabra Mauler activating at (0, 16); the cell (0, 8)
    -- is rim 6.5" from the Sentinel (in its 10" band), (0, 13) rim 11.5".
    local function board()
        card_unit("s", "player1", "Arcane Sentinel", 0, 0)
        card_unit("m", "player2", "Cabra Mauler", 0, 16, { health = 4 })
        activate("m")
    end

    it("the band is the engine's: 10 inches, line of effect", function()
        board()
        local inband = scope(function()
            return PP.ow_lines("m", { 0, 1, 8 })
        end)
        assert.are.equal(1, #inband)
        assert.is_true(inband[1].expected > 0)
        assert.are.equal(0, #scope(function()
            return PP.ow_lines("m", { 0, 1, 13 })
        end))
        rock("wall", -3, 3, 3, 3.5)
        assert.are.equal(0, #scope(function()
            return PP.ow_lines("m", { 0, 1, 8 })
        end))
    end)

    it("an exhausted holder does not react", function()
        board()
        State.units.s.exhausted = true
        assert.are.equal(0, #scope(function()
            return PP.ow_lines("m", { 0, 1, 8 })
        end))
    end)

    it("the move's verdict carries the shot; old: not", function()
        board()
        local on = scope(function()
            return PP.commit("m", { 0, 1, 8 }, "move")
        end)
        off("player2", "overwatch_price")
        local old = scope(function()
            return PP.commit("m", { 0, 1, 8 }, "move")
        end)
        assert.is_true(on.danger_now > old.danger_now + 0.5, on.danger_now .. " vs " .. old.danger_now)
        assert.is_true(on.survive < old.survive)
        assert.are.equal(1, on.overwatch)
    end)

    it("staying takes no Overwatch shot", function()
        board()
        local stay = scope(function()
            return PP.commit("m", State.units.m.position, "stay")
        end)
        assert.is_nil(stay.overwatch)
    end)
end)

-- ===========================================================================
-- K: a king's least-bad move never steps into contact
-- ===========================================================================

describe("S124 K: a king's least bad move into contact", function()
    -- Q G2 R4: Auric walked 5" into contact as the least bad move. PLACED:
    -- Sigrith Andravos (0, 8) activating; three refreshed enemy Cabra
    -- Maulers round (0, 0); ONE candidate, the cell (0, 1.9), rim 0.98" from two of them.
    local function board()
        card_unit("k", "player2", "Sigrith Andravos", 0, 8)
        card_unit("e1", "player1", "Cabra Mauler", -1.6, 0)
        card_unit("e2", "player1", "Cabra Mauler", 1.6, 0)
        card_unit("e3", "player1", "Cabra Mauler", 0, -1.6)
        activate("k")
    end

    local function ranked()
        local g = PP.goal_at(0, 1, 0, "enemy")
        local moves = {
            { kind = "move", destination = { 0, 1, 1.9 }, progress = 6.1, remaining = 1.9, goal = g },
        }
        return scope(function()
            return PP.rank_moves("k", moves, 2)
        end)
    end

    -- SEEDED (said): the ranking's verdict on the move is forced to a refusal
    -- as exposed as staying -- the Q G2 state, where every candidate was
    -- refused and least_bad's "x <= here_x" let the contact cell through.
    -- Only the least_bad filter is under test.
    local function refuse_moves()
        local orig = PP.commit
        stub(PP, "commit", function(uid, point, action, tid)
            local v = orig(uid, point, action, tid)
            if action == "move" then
                local stay = orig(uid, State.units[uid].position, "stay")
                v.ok, v.reason = false, "refused (seeded)"
                v.danger_now, v.danger_next = stay.danger_now, stay.danger_next
                v.survive = 1
            end
            return v
        end)
    end

    it("the contact cell is not taken; old: taken as the least bad", function()
        board()
        refuse_moves()
        off("player2", "joint_commit")
        assert.are.equal(0, #ranked())
        off("player2", "joint_commit", "king_stay")
        local old = ranked()
        assert.are.equal(1, #old)
        assert.is_true(old[1].least_bad)
    end)
end)

-- ===========================================================================
-- C: a relic carrier contests a husk
-- ===========================================================================

describe("S124 C: a carrier contests when it is cheap to", function()
    -- PLACED: a husk (0, 0); an enemy Cabra Mauler (exhausted, SPD 6) at
    -- (8, 0), rim 6.85" -- within its one move + 1"; the bot's Cabra Mauler
    -- carrying Veilpiercer at (0, 4). Nothing can strike the husk this round.
    local function board()
        husk("h", 0, 0)
        card_unit("e1", "player1", "Cabra Mauler", 8, 0, { exhausted = true })
        card_unit("c", "player2", "Cabra Mauler", 0, 4)
        State.units.c.attachments = { "Veilpiercer" }
        activate("c")
    end

    it("rulebook 12 condition 3 counts any enemy: contested; old: a carrier never contests", function()
        board()
        assert.is_true(PP.carrier("c"), "fixture: a carrier")
        assert.is_true(scope(function()
            return PP.contest_worth("c", "h")
        end))
        off("player2", "carrier_contest")
        assert.is_false(scope(function()
            return PP.contest_worth("c", "h")
        end))
    end)

    it("not when its expected loss there beats the stake", function()
        board()
        stub(PP, "exposure", function()
            return { expected_loss = 99, survive_now = 0 }
        end)
        assert.is_false(scope(function()
            return PP.contest_worth("c", "h")
        end))
    end)
end)

-- ===========================================================================
-- I: an idle unit contests a husk
-- ===========================================================================

describe("S124 I: the idle unit walks to contest", function()
    -- PLACED: a husk (0, 0); an enemy claimer Cabra Mauler (exhausted) at
    -- (8, 0); the bot's Knight of Astaris (SPD 5) at (0, 8), 2 moves away.
    it("its goal is the husk; old: not", function()
        husk("h", 0, 0)
        card_unit("e1", "player1", "Cabra Mauler", 8, 0, { exhausted = true })
        card_unit("n", "player2", "Knight of Astaris", 0, 8)
        activate("n")
        local g = scope(function()
            return PP.idle_goal("n")
        end)
        assert.is_table(g)
        assert.are.equal("husk", g.kind)
        assert.are.equal("h", g.id)
        off("player2", "idle_advance")
        local old = scope(function()
            return PP.idle_goal("n")
        end)
        assert.is_true(old == nil or old.kind ~= "husk")
    end)
end)

-- ===========================================================================
-- S125 alignment: Single Minded charges, Chaotic Impulse's price
-- ===========================================================================

describe("S124 S: no charge for a Single Minded unit", function()
    -- FAQ July 2026 SINGLE MINDED: "Can a unit with this ability perform
    -- actions that are not attack or move (such as a charge or a shift)? A:
    -- No." PLACED: the bot's Uncaged Experiment (Single Minded) at (0, 0), an
    -- enemy Cabra Mauler 5" (rim) away -- in charge reach, out of melee.
    it("the menu offers no charge; old: it did", function()
        card_unit("u", "player2", "Uncaged Experiment", 0, 0)
        card_unit("e", "player1", "Cabra Mauler", 0, 5 + 2 * R)
        activate("u")
        assert.is_true(State.current_activation.single_minded == true, "fixture: Single Minded")
        local function charges()
            local n = 0
            for _, a in
                ipairs(scope(function()
                    return Bot.legal_actions("u", { moves = false })
                end))
            do
                if a.kind == "charge" then
                    n = n + 1
                end
            end
            return n
        end
        assert.are.equal(0, charges())
        off("player2", "sm_no_charge")
        assert.is_true(charges() > 0, "old: the charge the door refuses")
    end)
end)

describe("S124 P: Chaotic Impulse's reveal is paid", function()
    -- FAQ July 2026 EFFIGY OF CHAOS: "Q: If a spell is revealed through
    -- Chaotic Impulse, do I still need to spend echo to play it? A: Yes."
    -- PLACED: the bot's Cabra Mauler activating; Chaotic Bargain (2) revealed.
    local function answers(echo)
        if not State.units.m then
            card_unit("m", "player2", "Cabra Mauler", 0, 0)
            activate("m")
        end
        State.players.player2.echo = echo
        return Bot.SPECIFIC.chaotic_impulse({
            type = "chaotic_impulse",
            player_key = "player2",
            context = { card = "Chaotic Bargain" },
        })
    end

    it("with the echo for it and the reserve, it is played", function()
        assert.is_true(#answers(20) > 0)
    end)

    it("without the echo it is not; old: played as free", function()
        assert.are.equal(0, #answers(1))
        off("player2", "impulse_paid")
        H.reset()
        assert.is_true(#answers(1) > 0)
    end)
end)
