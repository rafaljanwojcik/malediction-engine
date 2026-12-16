-- S114 (phase 3L step 8): the zero-move root cause, the round plan, the
-- engine-aligned husk geometry and the play-test items.
--
--   Z   the sampler's ring (key "spread"): an exact post off the battlefield
--       left a mobile unit with no move at all
--   C   a charge the straight-in door refuses, a flank the engine accepts
--       (key "charge_flank" -- REMOVED S129: the engine refuses a flank)
--   L   the ranking refuses everything: the least-bad step survives (key
--       "least_bad"), never into more exposure
--   B   one round plan per seat (key "block_plan"): stage outside reach,
--       slots by role, persistent, the block goes once gathered
--   N   the lone long charge (key "lone_next")
--   I   a bid for initiative takes the first activation (key "bid_first")
--   D   Chaotic Impulse's channel while the active unit is dying ("dying_cast")
--   G   the husk radius the engine measures (Endgame.husk_radius)
--
-- Every unit is a REAL CARD_DB row; positions are PLACED (said so at each
-- board). Where a rule depends on a game rule the line is quoted.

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

local function husk(id, x, z, extra)
    State.husks[id] = { position = { x, 1, z }, active = true }
    for k, v in pairs(extra or {}) do
        State.husks[id][k] = v
    end
end

local function dist(a, b)
    return math.sqrt((a[1] - b[1]) ^ 2 + (a[3] - b[3]) ^ 2)
end

---A short region (blocks movement and a landing, not sight), the s100 /
---s105 rock door with kind "short".
local function low_wall(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "S114 Wall " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = { { kind = "short", polygon = poly } },
        skills = {},
    })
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

local function first_move(list)
    for _, a in ipairs(list) do
        local v = type(a.value) == "table" and a.value
        if v and v.action == "move" then
            return a
        end
    end
    return nil
end

local function off(pk, keys)
    local t = {}
    for _, k in ipairs(keys) do
        t[k] = true
    end
    Bot.TUNE_OFF[pk] = t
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
    _tts_mock.restore()
end)

-- ===========================================================================
-- Z: the zero-move root cause
-- ===========================================================================

describe("S114 Z: a mobile unit with legal moves always gets some", function()
    -- Measured (headless, 12 Hard games each): of the zero-move turns whose
    -- sampler returned nothing, the search failures were exact posts OFF the
    -- battlefield or inside a rock (the fan only probes the cone toward that
    -- one point) and goals whose approach was crowded by the unit's own block.
    -- The board of play-test game seed 503 R2: a Boneclaw Raider at
    -- (-14.2, 6.8), its "behind" post at (-15.5, 8.7) -- off the 30" board.
    local function post_board()
        card_unit("me", "player1", "Boneclaw Raider", -14.2, 6.8)
        card_unit("e1", "player2", "Cabra Mauler", 10, -10) -- PLACED, far
        Bot.set_level("player1", "hard")
        return PP.goal_at(-15.5, 1, 8.7, "behind")
    end

    it("fixture: the post is off the battlefield and the unit has legal moves", function()
        local goal = post_board()
        assert.is_false(Movement.base_in_bounds(goal.position, R))
        local legal = 0
        for k = 0, 11 do
            local a = k * math.pi / 6
            local p = { -14.2 + 3 * math.cos(a), 1, 6.8 + 3 * math.sin(a) }
            local v = Movement.validate_move("me", p)
            if v.valid then
                legal = legal + 1
            end
        end
        assert.is_true(legal >= 4, "legal 3-inch steps: " .. legal)
    end)

    it("old: the sampler returns nothing; spread: legal steps of 2 inches or more", function()
        local goal = post_board()
        off("player1", { "spread" })
        assert.are.equal(0, #Bot.sample_moves("me", goal))
        Bot.TUNE_OFF = {}
        local list = Bot.sample_moves("me", goal)
        assert.is_true(#list >= Bot.TUNE.SPREAD_MIN, "moves: " .. #list)
        for _, m in ipairs(list) do
            assert.is_true(Movement.validate_move("me", m.destination).valid)
            assert.is_true(dist(m.destination, State.units.me.position) >= Bot.TUNE.SPREAD_MIN_STEP - 1e-6)
            assert.is_true(m.spread)
        end
        -- the nearest point to the post first (the sampler's order)
        local best = math.huge
        for _, m in ipairs(list) do
            best = math.min(best, m.remaining)
        end
        assert.are.equal(best, list[1].remaining)
    end)

    it("no ring point ends on Hazardous ground (hazard lever on)", function()
        local goal = post_board()
        local dry = Bot.sample_moves("me", goal)
        assert.is_true(#dry >= 1)
        local p0 = dry[1].destination
        -- PLACED: a Hazardous piece on the first ring point the dry board kept
        Terrain.register_terrain({
            guid = "HZ",
            card_name = "S114 Hazard",
            position = { p0[1], 0, p0[3] },
            radius = 1,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        assert.is_true(Bot.tuned("player1", "hazard"))
        local pieces = Bot._hazard_pieces()
        assert.is_true(Bot.hazard_at(p0, R, pieces) > 0, "fixture: the piece is wet")
        local list = Bot.sample_moves("me", goal)
        assert.is_true(#list >= 1)
        for _, m in ipairs(list) do
            assert.are.equal(0, Bot.hazard_at(m.destination, R, pieces), "a wet ring point")
        end
    end)

    it("a ring point never walks back along the unit's last step", function()
        post_board()
        activate("me")
        -- the activation began 3" NORTH: its first move went south; the
        -- goal is further south, so walking back north is the undo
        PP.act_from.me = {
            act = State.current_activation,
            game = State.units,
            x = -14.2,
            z = 9.8,
            sig = PP.threat_sig("player1"),
        }
        local goal = PP.goal_at(-14.2, 1, 12.5, "behind")
        local back = {
            kind = "move",
            destination = { -14.2, 1, 9.3 },
            remaining = 3.2,
            progress = 2.5,
            spread = true,
            goal = goal,
        }
        -- every move refused, none more exposed: least_bad would rescue it
        local real = PP.commit
        stub(PP, "commit", function(uid, point, action, tid)
            local v = real(uid, point, action, tid)
            if action == "move" then
                v.ok, v.reason = false, "alone"
                v.danger_now, v.danger_next = 0, 0
            end
            return v
        end)
        local function rank()
            return H.scope(function()
                return PP.rank_moves("me", { back }, 2)
            end)
        end
        assert.are.equal(0, #rank(), "the undo is cut before the rescue")
        -- S115: no_backtrack makes the same cut for every move (old: both off)
        off("player1", { "spread", "no_backtrack" })
        assert.are.equal(1, #rank(), "old: no cut, the rescue takes it")
    end)

    it("the ring is not asked when the fan keeps enough", function()
        card_unit("me", "player1", "Boneclaw Raider", 0, 0)
        card_unit("e1", "player2", "Cabra Mauler", 12, 0)
        Bot.set_level("player1", "hard")
        local list = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#list >= 2)
        for _, m in ipairs(list) do
            assert.is_nil(m.spread)
        end
    end)

    it("Easy never asks the ring", function()
        local goal = post_board()
        Bot.set_level("player1", "easy")
        for _, m in ipairs(Bot.sample_moves("me", goal)) do
            assert.is_nil(m.spread)
        end
    end)
end)

-- ===========================================================================
-- C: the flank charge -- REMOVED in S129
-- ===========================================================================

describe("S114 C (amended S129, S250): a charge the straight-in door refuses has no flank", function()
    -- Play-test M (G1 R4): charge_door_landing "destination overlaps
    -- obstacle" while validate_charge_destination accepted 133 landings.
    -- S114 answered with a flank landing round the wall. S128 (engine) /
    -- S129 (bot): July 2026 rulebook p12, Charge: "If the charging unit's base
    -- is unable to reach the target without leaving the traced LoS, then the
    -- unit cannot make a charge against that enemy." Charge Example 2: "while
    -- the Mauler can make it to the side of the Shieldmage, it cannot be
    -- positioned out of the traced LoS trajectory for the charge, even if it
    -- still finishes in reach of the destination point." -- the flank is
    -- illegal, so no level offers this charge any more.
    -- PLACED: a low wall under the straight-in landing only.
    local function board(level)
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        card_unit("far", "player2", "Cabra Mauler", 14, 14)
        low_wall("W", 6.0, -0.3, 6.6, 0.3)
        Bot.set_level("player1", level or "hard")
        activate("me")
    end

    local function charges(list)
        local out = {}
        for _, e in ipairs(list) do
            if e.kind == "charge" then
                table.insert(out, e)
            end
        end
        return out
    end

    it("fixture: the gate accepts, the straight-in door refuses", function()
        board()
        assert.is_true(Movement.validate_charge("me", "tg").valid)
        assert.is_nil((Movement.charge_door_landing("me", "tg")))
    end)

    it("S248: the old 60-degree landing keeps its base on the line; a 90-degree flank is refused", function()
        board()
        local ru, re = Movement.base_radius_of(State.units.me), Movement.base_radius_of(State.units.tg)
        local rr = Movement.to_tts(ru + re + 0.06)
        local function round_tg(deg)
            local a = math.rad(180 - deg)
            return { 8 + math.cos(a) * rr, 1, math.sin(a) * rr }
        end
        -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays on
        -- a traced line, Movement.charge_base_on_traced_line): the flank the
        -- S114 search tried -- 60 degrees round the target from the line to
        -- the charger, at base contact, clear of the wall -- keeps its base
        -- 0.67" from the clear tangent line: refused S128..S247 as a flank,
        -- on the trajectory now. (Its straight lane grazes the low wall, so
        -- the landing as a whole is still refused -- for the path, never as a
        -- flank. AMENDED S250: the bots now take the charge aid's landing when
        -- the straight-in one is refused -- the cases below.)
        local d60 = round_tg(60)
        local me, tg = State.units.me, State.units.tg
        assert.is_true((Movement.charge_base_on_traced_line("me", me, "tg", tg, d60, ru)))
        local side = Movement.validate_charge_destination("me", "tg", d60)
        assert.is_falsy(side.off_trajectory, tostring(side.reason))
        assert.is_falsy(tostring(side.reason):find("cannot flank", 1, true), tostring(side.reason))
        -- a true flank, 90 degrees round at this gap (0.06"): the base 0.82" off
        -- every traced line, its straight lane clear of the wall
        local res = Movement.validate_charge_destination("me", "tg", round_tg(90))
        assert.is_false(res.valid)
        assert.is_true(res.off_trajectory == true, tostring(res.reason))
    end)

    -- AMENDED S250: was "no level offers the charge". The landing rule follows
    -- the rulebook since 2026-12-15 (the base stays on a traced line), so this
    -- board has a legal charge round the wall's side -- the one the click-to-
    -- charge aid offers (Movement.charge_targets). S250 (owner: the bots use
    -- the side landings) makes every level offer it at the aid's landing; the
    -- straight-in landing is still refused (the fixture above). The flank
    -- itself stays illegal (the 90-degree case above).
    for _, level in ipairs({ "easy", "normal", "hard" }) do
        it("every level offers the charge at the aid's side landing (" .. level .. ")", function()
            board(level)
            H.reset()
            local c = charges(Bot.legal_actions("me", { moves = false }))
            assert.are.equal(1, #c)
            assert.are.equal("tg", c[1].target_id)
            local aid = nil
            for _, e in ipairs(Movement.charge_targets("me")) do
                if e.target_id == "tg" then
                    aid = e
                end
            end
            assert.are.equal("ok", aid and aid.status)
            assert.is_near(aid.landing[1], c[1].destination[1], 1e-9)
            assert.is_near(aid.landing[3], c[1].destination[3], 1e-9)
            assert.is_true(Phases._charge_landing("me", "tg", c[1].destination).valid)
        end)
    end

    it("Bot.charge_flank and its key are gone", function()
        assert.is_nil(Bot.charge_flank)
        for _, k in ipairs(Bot.S114_KEYS) do
            assert.are_not.equal("charge_flank", k)
        end
        assert.is_nil(Bot.TUNE.CHARGE_FLANK)
    end)

    it("a straight-in charge the door accepts is still offered, its landing on the trajectory", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        Bot.set_level("player1", "hard")
        activate("me")
        H.reset()
        local c = charges(Bot.legal_actions("me", { moves = false }))
        assert.are.equal(1, #c)
        assert.is_true(Movement.validate_charge_destination("me", "tg", c[1].destination).valid)
        assert.is_true(Movement.on_charge_trajectory(State.units.me.position, c[1].destination, State.units.tg))
    end)
end)

-- ===========================================================================
-- L: the least-bad step
-- ===========================================================================

describe("S114 L: when the ranking refuses every move", function()
    local function board()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("e1", "player2", "Cabra Mauler", 0, 28) -- PLACED, out of reach
        Bot.set_level("player1", "hard")
        activate("me")
    end

    local function refuse(danger_move)
        local real = PP.commit
        stub(PP, "commit", function(uid, point, action, tid)
            local v = real(uid, point, action, tid)
            if action == "move" then
                v.ok, v.reason = false, "alone"
                v.danger_now, v.danger_next = danger_move, danger_move
            end
            return v
        end)
    end

    local function moves()
        return {
            {
                kind = "move",
                destination = { 0, 1, 5 },
                remaining = 22,
                progress = 5,
                goal = { kind = "enemy", position = { 0, 1, 28 }, id = "e1" },
            },
        }
    end

    it("old: nothing survives; least_bad: the progressing step no more exposed than staying", function()
        board()
        refuse(0)
        off("player1", { "least_bad" })
        assert.are.equal(0, #H.scope(function()
            return PP.rank_moves("me", moves(), 2)
        end))
        Bot.TUNE_OFF = {}
        local out = H.scope(function()
            return PP.rank_moves("me", moves(), 2)
        end)
        assert.are.equal(1, #out)
        assert.is_true(out[1].least_bad)
    end)

    it("staying is truly better: the step is more exposed than standing", function()
        board()
        refuse(5)
        assert.are.equal(0, #H.scope(function()
            return PP.rank_moves("me", moves(), 2)
        end))
    end)

    it("a step under MOVE_MIN_PROGRESS is not rescued", function()
        board()
        refuse(0)
        local m = moves()
        m[1].progress = 0.2
        assert.are.equal(0, #H.scope(function()
            return PP.rank_moves("me", m, 2)
        end))
    end)
end)

-- ===========================================================================
-- B: the round plan
-- ===========================================================================

describe("S114 B: one round plan per seat", function()
    -- PLACED: a three-unit block in its corner, an enemy pair far off
    -- (play-tests K / L / M: "first contact is always one or two units").
    local function board()
        card_unit("cab", "player1", "Armored Revenant", -10, -10)
        card_unit("kn", "player1", "Knight of Astaris", -11.5, -9)
        card_unit("xb", "player1", "Citadel Crossbowman", -11, -12)
        card_unit("e1", "player2", "Cabra Mauler", 8, 8)
        card_unit("e2", "player2", "Knight of Astaris", 9.5, 7)
        Bot.set_level("player1", "hard")
    end

    local function plan()
        H.reset()
        return H.scope(function()
            return PP.block_plan("player1")
        end)
    end

    local function slot(uid)
        H.reset()
        return H.scope(function()
            return PP.block_slot(uid)
        end)
    end

    it("the stage is outside every reach (+ margin) and toward the enemy", function()
        board()
        -- S118 amendment: "block_close" steps the stage line in 1/40ths and
        -- closes a stage the enemy reaches anyway CLOSE_SLACK inside the
        -- strike distance; this example pins S114's stage outside reach.
        -- S129 amendment (engine S128): and without S116's "slot_follow" --
        -- its stage sits at the block's strike distance from the enemy group,
        -- not outside the enemy's reach; this example met S114's rule only
        -- through a lateral offset that happened to clear a 12" charge. Every
        -- charge reach grew by the unit's melee reach (July 2026 rulebook p22
        -- CHARGE step 2: "... and is able to get in melee reach with 2x
        -- [SPD]."), and S114's rule is pinned on its own.
        off("player1", { "block_close", "slot_follow" })
        local p = plan()
        assert.is_table(p)
        local foes = {}
        H.reset()
        H.scope(function()
            for _, rec in ipairs(PP.snapshot().list) do
                if rec.owner == "player2" then
                    table.insert(foes, rec)
                end
            end
            assert.is_true((PP.block_safe(foes, p.sx, p.sz, 0.5, Bot.TUNE.BLOCK_MARGIN)))
            -- the same read written out: every enemy's charge / shot reach
            for _, e in ipairs(foes) do
                local reach = math.max(e.melee, e.melee_walk, e.melee_charge, e.shot, e.stand_shot)
                local rim = math.sqrt((e.x - p.sx) ^ 2 + (e.z - p.sz) ^ 2) - e.r - 0.5
                assert.is_true(rim > reach + Bot.TUNE.BLOCK_MARGIN, "outside " .. e.uid .. "'s reach")
            end
        end)
        -- closer to the objective than the block's centre
        local cx, cz = (-10 - 11.5 - 11) / 3, (-10 - 9 - 12) / 3
        assert.is_true(dist({ p.sx, 1, p.sz }, { p.ox, 1, p.oz }) < dist({ cx, 1, cz }, { p.ox, 1, p.oz }) - 3)
    end)

    it("slots by role: the front ahead of the shooter", function()
        board()
        local p = plan()
        local o = { p.ox, 1, p.oz }
        H.reset()
        local cl = H.scope(function()
            return { PP.dp_class(PP.roles("cab")), PP.dp_class(PP.roles("kn")), PP.dp_class(PP.roles("xb")) }
        end)
        assert.are.same({ "front", "guard", "back" }, cl, "fixture: the role classes")
        assert.is_true(dist(slot("cab"), o) < dist(slot("xb"), o) - 2)
    end)

    it("the plan persists while the enemy shuffles, and re-plans when it moves off", function()
        board()
        local p1 = plan()
        State.units.e1.position = { 8.8, 1, 8.2 }
        local p2 = plan()
        assert.is_true(p2.reused)
        assert.are.equal(p1.sx, p2.sx)
        State.units.e1.position = { 0, 1, 12 }
        State.units.e2.position = { 1, 1, 13 }
        local p3 = plan()
        assert.is_nil(p3.reused)
    end)

    it("a unit that cannot strike walks to its slot and stops there, not on at the enemy", function()
        board()
        -- S116 amendment: S114's stage read (slot_follow re-plans the stage
        -- at the strike distance; the joint commit keeps the slot itself).
        off("player1", { "slot_follow", "joint_commit" })
        local p = plan()
        local s = slot("cab")
        -- 3" short of its slot, on the line from the stage back home (the
        -- stored plan is reused: the objective has not moved)
        State.units.cab.position = { s[1] - 3 * p.fx, 1, s[3] - 3 * p.fz }
        activate("cab")
        local new = first_move(menu("cab"))
        assert.is_truthy(new)
        assert.is_true(dist(new.value.destination, s) <= 1.0, "at its slot")
        -- S115: no_backtrack off too (its goal lock would keep the slot the
        -- first read of this activation chose)
        off("player1", { "block_plan", "no_backtrack", "slot_follow", "joint_commit" })
        local old = first_move(menu("cab"))
        assert.is_truthy(old)
        assert.is_true(dist(old.value.destination, s) > 2, "old: on past it toward the enemy")
    end)

    it("a unit that can strike this activation keeps its own goal", function()
        board()
        local far = { kind = "enemy", position = State.units.e1.position, id = "e1" }
        H.reset()
        assert.is_table(
            H.scope(function()
                return PP.block_goal("cab", far)
            end),
            "out of reach: the slot"
        )
        -- PLACED: an enemy inside the Revenant's charge reach (the fight
        -- plan and the gathered read held out, so only the reach decides)
        card_unit("e3", "player2", "Cabra Mauler", -4, -10)
        stub(PP, "fight_plan", function()
            return { fights = {}, of = {} }
        end)
        stub(PP, "block_gathered", function()
            return false
        end)
        H.reset()
        assert.is_nil(H.scope(function()
            return PP.block_goal("cab", { kind = "enemy", position = State.units.e3.position, id = "e3" })
        end))
    end)

    it("the block goes once gathered at its stage", function()
        board()
        -- S116 amendment: S114's release; under "joint_commit" the round's
        -- commit decides who goes (s116 spec).
        off("player1", { "joint_commit", "slot_follow" })
        for _, id in ipairs({ "cab", "kn", "xb" }) do
            local s = slot(id)
            State.units[id].position = { s[1], 1, s[3] }
        end
        H.reset()
        assert.is_true(H.scope(function()
            return PP.block_gathered("player1")
        end))
        H.reset()
        assert.is_nil(H.scope(function()
            return PP.block_goal("cab", { kind = "enemy", position = State.units.e1.position, id = "e1" })
        end))
    end)

    it("two units are not a block (their posts keep them together)", function()
        card_unit("cab", "player1", "Cabra Mauler", -10, -10)
        card_unit("kn", "player1", "Knight of Astaris", -11.5, -9)
        card_unit("e1", "player2", "Cabra Mauler", 8, 8)
        Bot.set_level("player1", "hard")
        assert.is_nil(plan())
    end)
end)

-- ===========================================================================
-- N: the lone long charge
-- ===========================================================================

describe("S114 N: no lone charge that dies next round", function()
    -- Play-test L G2 R3: a fresh Custodian charged 11" from every ally into
    -- four enemy units. PLACED: a lone charger, a healthy target with three
    -- friends (all already activated: no threat THIS round).
    local function board()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        card_unit("a1", "player2", "Cabra Mauler", 10, 2, { exhausted = true })
        card_unit("a2", "player2", "Cabra Mauler", 10, -2, { exhausted = true })
        card_unit("a3", "player2", "Bloodfrenzy Berserker", 11, 0, { exhausted = true })
        State.units.tg.exhausted = true
        Bot.set_level("player1", "hard")
        activate("me")
    end

    it("old: the verdict passes; lone_next: refused, alone next round", function()
        board()
        local land = Movement.charge_door_landing("me", "tg")
        assert.is_table(land)
        off("player1", { "lone_next", "joint_commit" })
        H.reset()
        local old = H.scope(function()
            return PP.commit("me", land, "charge", "tg")
        end)
        assert.are_not.equal("alone next round", old.reason)
        -- S116 amendment: "joint_commit" refuses this lone charge first
        -- ("joint: no commit this round"); lone_next's own read without it.
        off("player1", { "joint_commit" })
        H.reset()
        local new = H.scope(function()
            return PP.commit("me", land, "charge", "tg")
        end)
        assert.is_false(new.ok)
        assert.are.equal("alone next round", new.reason)
        assert.is_true(new.s_next < Bot.TUNE.LONE_NEXT_SURVIVE)
    end)

    it("a charge's Hazardous run comes off the health it is judged with", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0, { health = 6 })
        card_unit("tg", "player2", "Armored Revenant", 8, 0) -- Counterattack
        Terrain.register_terrain({
            guid = "HZ",
            card_name = "S114 Hazard",
            position = { 4, 0, 0 },
            radius = 1,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        Bot.set_level("player1", "hard")
        activate("me")
        local land = Movement.charge_door_landing("me", "tg")
        assert.is_table(land)
        H.reset()
        local new = H.scope(function()
            return PP.commit("me", land, "charge", "tg")
        end)
        off("player1", { "lone_next" })
        H.reset()
        local old = H.scope(function()
            return PP.commit("me", land, "charge", "tg")
        end)
        assert.are.equal(3, new.hazard)
        assert.is_nil(old.hazard)
        assert.is_true(new.survive < old.survive, string.format("%.3f vs %.3f", new.survive, old.survive))
    end)

    it("with a friend that can join, the charge is judged as before", function()
        board()
        card_unit("pal", "player1", "Cabra Mauler", 2, 2)
        local land = Movement.charge_door_landing("me", "tg")
        H.reset()
        local v = H.scope(function()
            return PP.commit("me", land, "charge", "tg")
        end)
        assert.are_not.equal("alone next round", v.reason)
    end)
end)

-- ===========================================================================
-- I: initiative
-- ===========================================================================

describe("S114 I: what the seat bid for, it takes", function()
    -- game_rules 4.1.4: "Tie -> the player without initiative wins" (the
    -- holder's bid must be strictly higher: PP.bid_card's `need`); 4.3:
    -- "Initiative player chooses who activates first (or defers)".
    local function ask()
        H.reset()
        return Bot.decision_answers({ type = "action_first_activator", player_key = "player1", context = {} })
    end

    it("old: a defer read defers; bid_first: the bidder goes first", function()
        Bot.set_level("player1", "hard")
        stub(PP, "defer_first", function()
            return true
        end)
        PP.bid_made.player1 = { round = State.round, game = PP.game_token() }
        off("player1", { "bid_first" })
        assert.are.equal("player2", ask()[1].value.first)
        -- S118 amendment: "bid_value" takes the first activation only when
        -- acting first is still worth it (spec/s118_block_close_spec.lua B);
        -- this example pins S114's rule, so it is off here.
        off("player1", { "bid_value" })
        assert.are.equal("player1", ask()[1].value.first)
        PP.bid_made.player1 = { round = State.round - 1, game = PP.game_token() }
        assert.are.equal("player2", ask()[1].value.first, "last round's bid buys nothing now")
    end)
end)

-- ===========================================================================
-- D: Chaotic Impulse's channel while the active unit is dying
-- ===========================================================================

describe("S114 D: a channel with no activation left to be played in", function()
    -- game_rules 7.1: a Channel is "Played during the activation of an ally
    -- you own"; the engine then discards it ("the activation ended").
    local function decision()
        return { type = "chaotic_impulse", player_key = "player1", context = { card = "Cataclysmic Blast" } }
    end

    it("old: play offered; dying_cast: not while the active unit is at 0", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        Bot.set_level("player1", "hard")
        activate("me")
        assert.are.equal("channel", CARD_DB["Cataclysmic Blast"].card_type)
        stub(Bot._M5, "free_cast_ok", function()
            return true
        end)
        State.units.me.health = 0
        -- (S124 "impulse_paid" supersedes this rule -- the engine raises the
        -- offer only for a legal, PAID cast -- so it is off here: this is
        -- the S114 read)
        off("player1", { "dying_cast", "impulse_paid" })
        assert.are.equal(1, #Bot.SPECIFIC.chaotic_impulse(decision()))
        off("player1", { "impulse_paid" })
        assert.are.equal(0, #Bot.SPECIFIC.chaotic_impulse(decision()))
        State.units.me.health = 5
        assert.are.equal(1, #Bot.SPECIFIC.chaotic_impulse(decision()), "alive: played as before")
    end)
end)

-- ===========================================================================
-- G: the husk radius the engine measures
-- ===========================================================================

describe("S114 G: the bot's claim range is the engine's", function()
    it("a husk with a measured 0.55 base: in claim range for both, as the engine reads it", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        -- rim 0.95 to a 0.55 husk; 1.10 to the 0.4 default
        husk("h1", 0, R + 0.55 + 0.95, { guid = "hk1", base_radius = 0.55 })
        Bot.set_level("player1", "hard")
        assert.are.equal(0.55, Endgame.husk_radius(State.husks.h1))
        H.reset()
        assert.is_true(H.near_husk("me", "h1"))
        assert.is_true(Endgame.can_claim_relic("me", "h1").valid)
    end)

    it("a mock husk with no measurement keeps HUSK_BASE_RADIUS", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        husk("h1", 0, R + 0.4 + 1.05, { guid = "hk1" })
        Bot.set_level("player1", "hard")
        H.reset()
        assert.is_false(H.near_husk("me", "h1"))
    end)
end)
