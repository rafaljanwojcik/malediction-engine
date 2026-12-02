-- S122 (phase 3L step 14): the sampler past the board edge, the husk
-- pairing, the block's lone walk into reach, the bid and the deploy.
--
--   E   key "edge_slide": a fan point whose base overhangs the battlefield
--       slides back inside it (R G1 R1: Thundersteps' first move toward
--       husk_4 along the board edge was 2.5" of its 8"); the claim ring is
--       asked when no kept point is in the goal husk's claim range
--   A   key "assign_self": the husk pairing reads the deciding unit as
--       fresh (S G1: husk_4 free six rounds)
--   L   key "close_live": a closing step is the group's only while the
--       group closes (R G1 R3: Muq alone at the centre stage)
--   D   key "deny_reach": a claimer that can still act reaches a husk with
--       two moves (R G1 R3: the Gargoyle's uncontested claim)
--   B   key "bid_race": behind in the race, the initiative stake is raised
--   P   key "deploy_stage": PLAN_DEPLOY's pull only toward a stage outside
--       the enemy's reach (R G1 R4-R5: reinforcements killed unactivated)
--   K   key "king_next": a king's move is priced with next round's lines
--       (Q G2 R4: Auric into six enemies "no riskier than staying")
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
        card_name = "Edge Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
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

describe("S122 keys", function()
    it("Hard only, listed in Bot.S122_KEYS, off under TUNE_OFF", function()
        card_unit("a", "player2", "Cabra Mauler", 0, 0)
        assert.are.same(
            { "edge_slide", "assign_self", "close_live", "deny_reach", "bid_race", "deploy_stage", "king_next" },
            Bot.S122_KEYS
        )
        for _, k in ipairs(Bot.S122_KEYS) do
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
-- E: the fan along the board edge
-- ===========================================================================

describe("S122 E: the sampler slides along the board edge", function()
    -- R G1 R1 (seed 6201): Thundersteps (-13.81, 11.41), base 1.18", walked
    -- toward husk_4 (-14, -2) down the west edge; every point of the line
    -- lay 0.01-0.1" past x = -15 + r and read "destination off the
    -- battlefield"; the 24 calls went on bisecting refused rays and a 2.5"
    -- step was kept. PLACED: a Cabra Mauler (SPD 6, base 0.75") with its rim
    -- 0.05" off the west edge, a husk 14" down the edge, a little farther
    -- west than the Mauler (the line drifts off the board), two allies on the
    -- ends of the inward rays.
    local function edge_board()
        card_unit("m", "player2", "Cabra Mauler", -14.2, 8)
        husk("h", -14.45, -6)
        -- (two allies stand where the inward 15 and 30 degree rays end: the
        -- old fan's only full-length points off the edge line)
        card_unit("b1", "player2", "Cabra Mauler", -12.5, 2.3)
        card_unit("b2", "player2", "Cabra Mauler", -11.1, 2.9)
        card_unit("far", "player1", "Cabra Mauler", 14, -14, { exhausted = true })
    end

    local function best_progress()
        local goal = { position = State.husks.h.position, radius = 0.55, kind = "husk", id = "h" }
        Bot._sample_memo = nil
        local best = 0
        for _, m in ipairs(Bot.sample_moves("m", goal)) do
            best = math.max(best, m.progress or 0)
            assert.is_true(Movement.base_in_bounds(m.destination, 0.75), "every kept point is on the board")
        end
        return best
    end

    it("fixture: the straight line to the husk is off the board", function()
        edge_board()
        local p = { -14.2 + (-14.45 + 14.2) * 0.4, 1, 8 + (-6 - 8) * 0.4 }
        local ok, v = pcall(Movement.validate_move, "m", p)
        assert.is_true(ok)
        assert.is_false(v.valid)
        assert.truthy(tostring(v.reason):find("off the battlefield"))
    end)

    it("the first move covers the full SPD down the edge; old: a stub", function()
        edge_board()
        local spd = PP.snapshot().by_uid.m.spd
        assert.is_true(spd >= 5, "fixture: a mover")
        local on = scope(best_progress)
        assert.is_true(on >= spd - 0.3, "full run kept: " .. on)
        off("player2", "edge_slide")
        local old = scope(best_progress)
        assert.is_true(old < spd - 1, "old: only a short step: " .. old)
    end)

    it("a point that does not overhang is never moved", function()
        local p = { 3, 1, 4 }
        assert.are.equal(p, Bot.s122_inside(p, 0.75))
        local q = Bot.s122_inside({ -14.9, 1, 14.8 }, 0.75)
        assert.is_true(q[1] >= -15 + 0.75 and q[3] <= 15 - 0.75)
        assert.are.equal(1, q[2])
    end)
end)

describe("S122 E: the claim ring is asked when the rays end on the rock", function()
    -- R G1 R1: the full-SPD point "landed on or just past the Noxious
    -- Fleshgardens and read overlaps". PLACED: a husk (0, 0); a Cabra Mauler
    -- (SPD 6) at (0, 5); a tall rock (x -1.2..1.2, z 1..2.6) across the near half
    -- of the claim halo -- the rays that end IN the halo end on the rock.
    local function ring_board()
        husk("h", 0, 0)
        card_unit("m", "player2", "Cabra Mauler", 0, 5)
        rock("r1", -1.2, 1, 1.2, 2.6)
        card_unit("far", "player1", "Cabra Mauler", 14, -14, { exhausted = true })
    end

    local function claims()
        local goal = { position = State.husks.h.position, radius = 0.55, kind = "husk", id = "h" }
        Bot._sample_memo = nil
        local n = 0
        for _, m in ipairs(Bot.sample_moves("m", goal)) do
            local rim = dist(m.destination, State.husks.h.position) - 0.75 - 0.55
            if rim <= (Config.HUSK_CLAIM_RANGE or 1) + 1e-6 then
                n = n + 1
            end
        end
        return n
    end

    it("a cell of the claim ring is kept; old: none in claim range", function()
        ring_board()
        assert.is_true(scope(claims) >= 1)
        off("player2", "edge_slide")
        assert.are.equal(0, scope(claims))
    end)
end)

-- ===========================================================================
-- A: the husk pairing at the unit's own decision
-- ===========================================================================

describe("S122 A: the active unit is not 'exhausted' for the husk pairing", function()
    -- S G1 (seed 6301) R1-R6: husk_4 free, three bot units one activation
    -- from it; at each one's decision H.assignment gave the husk to a
    -- fresh ally (the engine exhausts a unit at activation START, so the
    -- deciding unit paid ASSIGN_FRESH_FIRST), and the ally, at its own
    -- decision, saw it given back. PLACED: husk (0, 0); two Knights of
    -- Astaris (same echo, both one activation away): "near" 3" from the
    -- halo, "far" 6"; no enemy within 20".
    local function pair_board()
        husk("h", 0, 0)
        card_unit("near", "player2", "Knight of Astaris", 0, 4.9)
        card_unit("far", "player2", "Knight of Astaris", 7.9, 0)
        card_unit("foe", "player1", "Cabra Mauler", -14, -14, { exhausted = true })
    end

    it("fixture: both reach the halo in one activation", function()
        pair_board()
        scope(function()
            assert.are.equal(1, H.eta("near", H.husk_gap("near", "h")))
            assert.are.equal(1, H.eta("far", H.husk_gap("far", "h")))
            assert.is_true(H.husk_gap("near", "h") < H.husk_gap("far", "h"))
        end)
    end)

    it("at its own activation the nearer unit keeps the husk; old: given to the fresh ally", function()
        pair_board()
        activate("near")
        assert.is_true(State.units.near.exhausted, "fixture: the engine exhausts at activation start")
        assert.are.equal(
            "h",
            scope(function()
                return H.assignment("player2").near
            end)
        )
        off("player2", "assign_self")
        assert.are.equal(
            "h",
            scope(function()
                return H.assignment("player2").far
            end),
            "old: the husk went to the ally"
        )
    end)

    it("a unit that really has acted still yields to a fresh one", function()
        pair_board()
        State.units.near.exhausted = true
        activate("far")
        assert.are.equal(
            "h",
            scope(function()
                return H.assignment("player2").far
            end)
        )
    end)
end)

-- ===========================================================================
-- L: the closing block is counted from the board as it stands
-- ===========================================================================

describe("S122 L: a closing step is the group's only while the group closes", function()
    -- R G1 (seed 6201) R3: the round's plan read "close" at the seat's
    -- first decision (Thundersteps, 16" of flight, could reach its slot);
    -- Thundersteps then flew to its corner, and Muq walked 12" alone to the
    -- centre stage as "the group's arrival" (PP.closing_to_slot), in reach
    -- of three shooters; shot 18 -> 8 next round. PLACED: an armed enemy
    -- Cabra Mauler (0, -10); three bot Knights of Astaris -- "a" (0, 6)
    -- activating, "b" and "c" exhausted far behind (-12, 14), (12, 14);
    -- the round's plan pinned to "close" as the first decision left it.
    local function close_board(b_fresh, c_fresh)
        card_unit("foe", "player1", "Cabra Mauler", 0, -10)
        card_unit("a", "player2", "Knight of Astaris", 0, 6)
        -- (fresh: beside "a", two moves from their slots)
        local bx, bz = -12, 14
        if b_fresh then
            bx, bz = -3, 7
        end
        card_unit("b", "player2", "Knight of Astaris", bx, bz, { exhausted = not b_fresh })
        local cx, cz = 12, 14
        if c_fresh == nil then
            c_fresh = b_fresh
        end
        if c_fresh then
            cx, cz = 3, 7
        end
        card_unit("c", "player2", "Knight of Astaris", cx, cz, { exhausted = not c_fresh })
        activate("a")
        PP.close_mem.player2 = {
            game = PP.game_token(),
            round = State.round,
            phase = tostring(State.current_phase),
            mode = "close",
        }
    end

    local function closing()
        local slot = PP.block_slot("a")
        assert.truthy(slot, "fixture: a has a slot")
        return PP.closing_to_slot("a", slot)
    end

    it("fixture: three movers with slots; the others far from theirs", function()
        close_board(false)
        scope(function()
            assert.are.equal("close", PP.block_close("player2"))
            local movers, arrive = PP.close_count("player2")
            assert.are.equal(3, movers)
            assert.are.equal(1, arrive, "only the active unit reaches its slot")
        end)
    end)

    it("alone, its step to the slot is no group arrival; old: it was", function()
        close_board(false)
        assert.is_false(scope(closing))
        off("player2", "close_live")
        assert.is_true(scope(closing), "old: the round's memo let it walk in alone")
    end)

    it("two of three closing is not the group (BLOCK_MIN); old: it was", function()
        close_board(true, false)
        scope(function()
            local movers, arrive = PP.close_count("player2")
            assert.are.equal(3, movers)
            assert.are.equal(2, arrive, "fixture: one member walked elsewhere")
        end)
        assert.is_false(scope(closing))
        off("player2", "close_live")
        assert.is_true(scope(closing))
    end)

    -- Q G2 (seed 6102) R4: Auric walked into six enemies first as "the
    -- group's arrival" -- the Mauler and the Exemplar could still reach
    -- their slots and never came. PLACED: close_board with a Seeker
    -- (Sigrith Andravos) as "a", "b" and "c" fresh two moves from theirs.
    local function king_board()
        card_unit("foe", "player1", "Cabra Mauler", 0, -10)
        card_unit("a", "player2", "Sigrith Andravos", 0, 6)
        card_unit("b", "player2", "Knight of Astaris", -3, 7)
        card_unit("c", "player2", "Knight of Astaris", 3, 7)
        activate("a")
        PP.close_mem.player2 = {
            game = PP.game_token(),
            round = State.round,
            phase = tostring(State.current_phase),
            mode = "close",
        }
    end

    it("a king closes behind the group: the others not yet there; old: it went", function()
        king_board()
        scope(function()
            assert.is_true(PP.roles("a").king, "fixture: a Seeker is a king")
            local movers, arrive = PP.close_count("player2")
            assert.are.equal(3, movers)
            assert.are.equal(3, arrive, "fixture: the others can still reach their slots")
        end)
        assert.is_false(scope(closing))
        off("player2", "close_live")
        assert.is_true(scope(closing))
    end)

    it("a king closes once the others stand at their slots", function()
        king_board()
        -- (the others stand AT their slots: a's own slot is the plan's, b's
        -- and c's are where they stand -- moving them would move the plan)
        local real = PP.block_slot
        stub(PP, "block_slot", function(uid)
            if uid == "b" or uid == "c" then
                local q = State.units[uid].position
                return { q[1], q[2], q[3] }
            end
            return real(uid)
        end)
        assert.is_true(scope(closing))
    end)

    it("with the others still able to reach their slots, it closes", function()
        close_board(true)
        scope(function()
            local movers, arrive = PP.close_count("player2")
            assert.are.equal(3, movers)
            assert.are.equal(3, arrive)
        end)
        assert.is_true(scope(closing))
    end)
end)

-- ===========================================================================
-- D: an enemy claimer reaches a husk with its activation's two moves
-- ===========================================================================

describe("S122 D: contest_worth reads the claimer's two moves", function()
    -- R G1 R3: the Gargoyle 13" from husk_3 read "cannot claim" (one move),
    -- walked there with two and claimed uncontested. Rulebook 2 AP per
    -- activation, a move costs 1 (Config.AP_PER_ACTIVATION, AP_COST_MOVE).
    -- PLACED: husk (0, 0); a bot Knight of Astaris (0, 8); an enemy Knight
    -- of Astaris (SPD 5) whose rim to the husk is 8" -- past one move and
    -- the 1" claim range, inside two.
    local function deny_board(exhausted)
        husk("h", 0, 0)
        card_unit("me", "player2", "Knight of Astaris", 0, 8)
        card_unit("foe", "player1", "Knight of Astaris", 8 + R + 0.55, 0, { exhausted = exhausted })
    end

    it("fixture: the claimer is two moves away, one SPD 5", function()
        deny_board(false)
        assert.are.equal(5, PP.snapshot().by_uid.foe.spd)
    end)

    it("a claimer that can still act is contested; old: not", function()
        deny_board(false)
        assert.is_true(scope(function()
            return PP.contest_worth("me", "h")
        end))
        off("player2", "deny_reach")
        assert.is_false(scope(function()
            return PP.contest_worth("me", "h")
        end))
    end)

    it("an exhausted claimer keeps the one-move read: not contested", function()
        deny_board(true)
        assert.is_false(scope(function()
            return PP.contest_worth("me", "h")
        end))
    end)
end)

-- ===========================================================================
-- B: behind in the race, the initiative is worth more
-- ===========================================================================

describe("S122 B: the initiative stake behind in the race", function()
    -- R G1 R5: 20-32 (the opponent's projection within RACE_NEAR of 40),
    -- the bot passed its bid on a 5.2 stake. PLACED: a bot Cabra Mauler
    -- (0, 0) beside an enemy Knight of Astaris at 1 hp (0, 1.6) -- a kill
    -- whoever goes first; mastery 30 (bot) vs 35: behind, not losing (5 <
    -- RACE_LOSING).
    local function race_board()
        card_unit("m", "player2", "Cabra Mauler", 0, 0)
        card_unit("k", "player1", "Knight of Astaris", 0, 1.6, { health = 1 })
        State.players.player2.mastery = 30
        State.players.player1.mastery = 35
    end

    it("fixture: behind, not losing, a swing on the board", function()
        race_board()
        scope(function()
            local r = PP.race("player2")
            assert.is_true(r.behind)
            assert.is_false(r.losing)
        end)
    end)

    it("the stake is raised by BID_LOSING; old: not", function()
        race_board()
        local on = scope(function()
            return PP.first_swing("player2")
        end)
        off("player2", "bid_race")
        local old = scope(function()
            return PP.first_swing("player2")
        end)
        assert.is_true(old > 0, "fixture: a swing")
        assert.is_true(math.abs(on - old * Bot.TUNE.BID_LOSING) < 1e-6, on .. " vs " .. old)
    end)

    it("level or ahead, the stake is unchanged", function()
        race_board()
        State.players.player1.mastery = 30
        local on = scope(function()
            return PP.first_swing("player2")
        end)
        off("player2", "bid_race")
        local old = scope(function()
            return PP.first_swing("player2")
        end)
        assert.are.equal(old, on)
    end)
end)

-- ===========================================================================
-- P: a stage the enemy reaches pulls no reinforcement
-- ===========================================================================

describe("S122 P: PLAN_DEPLOY's pull only toward a stage outside the reach", function()
    -- R G1 R4-R5: reinforcements placed toward the centre stage, inside
    -- the reach of the seat holding the initiative, died before acting.
    -- PLACED: three bot Knights of Astaris (-3, 9), (0, 9), (3, 9); two
    -- enemy Deadeye Archers (-1, -3), (1, -3) -- the stage at the Knights'
    -- strike distance lies inside the archers' reach.
    local function stage_board()
        card_unit("a", "player2", "Knight of Astaris", -3, 9)
        card_unit("b", "player2", "Knight of Astaris", 0, 9)
        card_unit("c", "player2", "Knight of Astaris", 3, 9)
        card_unit("e1", "player1", "Deadeye Archer", -1, -3)
        card_unit("e2", "player1", "Deadeye Archer", 1, -3)
        State.current_phase = "deploy"
    end

    -- the pull: the base score at a point 10" behind the stage with
    -- plan_deploy on, less the score with it off
    local function pull(keys_off)
        Bot.TUNE_OFF.player2 = keys_off
        return scope(function()
            local plan = PP.block_plan("player2")
            assert.truthy(plan, "fixture: a block plan")
            local p = { plan.sx - 10 * plan.fx, 1, plan.sz - 10 * plan.fz }
            local tags = PP.card_roles("Knight of Astaris") or {}
            local cls = PP.dp_class(tags)
            local ctx = PP.dp_ctx("player2")
            return PP.dp_base_score("player2", "Knight of Astaris", tags, cls, p, R, ctx)
        end)
    end

    it("fixture: the stage lies in the enemy's reach", function()
        stage_board()
        local mode = scope(function()
            return PP.block_close("player2")
        end)
        assert.truthy(mode)
        assert.are_not.equal("stage", mode)
    end)

    it("no pull toward it; old: pulled", function()
        stage_board()
        local on = pull({})
        local base = pull({ plan_deploy = true })
        assert.is_true(math.abs(on - base) < 1e-9, "no pull: " .. on .. " vs " .. base)
        local old = pull({ deploy_stage = true })
        assert.is_true(old < base - 1, "old: pulled toward the stage")
    end)
end)

-- ===========================================================================
-- K: a king's move is priced with next round's lines
-- ===========================================================================

describe("S122 K: a king's walk into the reach of enemies that have acted", function()
    -- Q G2 (seed 6102) R4: Auric walked into six enemies that had all acted
    -- this round -- PP.commit read "no riskier than staying" (this round's
    -- lines only); the enemy may act first next round (NEXT_FIRST_P).
    -- PLACED: Sigrith Andravos (0, 8) activating; three exhausted enemy
    -- Cabra Maulers round (0, 0); the cell (0, 2) beside them.
    local function king_board()
        card_unit("k", "player2", "Sigrith Andravos", 0, 8)
        card_unit("e1", "player1", "Cabra Mauler", -1.6, 0, { exhausted = true })
        card_unit("e2", "player1", "Cabra Mauler", 1.6, 0, { exhausted = true })
        card_unit("e3", "player1", "Cabra Mauler", 0, -1.6, { exhausted = true })
        activate("k")
    end

    local function verdict(p)
        return scope(function()
            return PP.commit("k", p, "move")
        end)
    end

    it("fixture: nothing that can still act reaches the cell; next round they do", function()
        king_board()
        scope(function()
            local now, all = PP.reach_count("k", 0, 2)
            assert.are.equal(0, now)
            assert.is_true(all >= 2)
        end)
    end)

    -- (the joint filter off: on this board it refuses the cell for a
    -- reason of its own; in Q G2 the closing block's exemption let the walk
    -- reach this line)
    it("the walk is no longer 'no riskier than staying'; old: it was", function()
        king_board()
        off("player2", "joint_commit")
        local v = verdict({ 0, 1, 2 })
        assert.are_not.equal("no riskier than staying", v.reason)
        assert.is_true((v.next_loss or 0) > 0)
        off("player2", "joint_commit", "king_next")
        assert.are.equal("no riskier than staying", verdict({ 0, 1, 2 }).reason)
    end)

    it("a king already in next round's reach: a step as exposed is no riskier", function()
        -- PLACED: the same board, Sigrith already beside the Maulers at
        -- (0, 2.4); the step to (0.3, 2.4) is as exposed as standing.
        king_board()
        State.units.k.position = { 0, 1, 2.4 }
        off("player2", "joint_commit")
        local v = verdict({ 0.3, 1, 2.4 })
        assert.is_true((v.next_loss or 0) > 0, "fixture: next round's lines reach it")
        assert.are.equal("no riskier than staying", v.reason)
    end)

    it("a step that stays out of every reach is still no riskier than staying", function()
        king_board()
        off("player2", "joint_commit")
        assert.are.equal("no riskier than staying", verdict({ 0, 1, 11 }).reason)
    end)
end)

-- ===========================================================================
-- G: engagement reads stay distance only (engine S121)
-- ===========================================================================

describe("S122 G: the bot's engagement reads ignore line of effect", function()
    -- S121: Movement.is_within_position now requires LoE (July RB p11 "Whenever
    -- a spell, action, ability, or effect requires a measurement, it also
    -- requires LoE."); engagement is distance only in the engine
    -- (Engagement), so the bot's engagement reads use Bot._within_pos_dist.
    -- PLACED: an enemy Knight 0.5" (rim) from a point; LoE stubbed blocked.
    -- S124: engagement needs LoE since S123 (owner ruling); a Hard seat's
    -- read is now the engine's (key "loe_engage", s124 G). This example has
    -- no bot seat deciding (player1 active), so it keeps the S122 read.
    it("within engagement range with LoE blocked: in for the bot, out for is_within_position", function()
        card_unit("k", "player1", "Knight of Astaris", 0, 0)
        local p = { 0, 1, R + 0.5 + R }
        stub(Movement, "unit_point_in_loe", function()
            return false
        end)
        assert.is_false(Movement.is_within_position("k", p, Config.ENGAGEMENT_RANGE or 1, R))
        assert.is_true(Bot._within_pos_dist("k", p, Config.ENGAGEMENT_RANGE or 1, R))
        assert.is_false(Bot._within_pos_dist("k", { 0, 1, R + 1.5 + R }, Config.ENGAGEMENT_RANGE or 1, R))
    end)
end)
