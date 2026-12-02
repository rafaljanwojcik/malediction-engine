-- S115: tests that kill the bot mutations S109-S114 left alive (the
-- mutation runs in scratchpad s112m / review_s6 / s114). Each `it` names the
-- mutation it kills. The levers are read through their own returns:
--
--   R   the banded post ring (Bot.route_moves) and the POST dead band
--   F   the fire post (PP.fire_post): safe-first, no post without sight
--   M   the menu's fight priorities (PP.plan_menu, key "group_attack")
--   O   the round order (PP.round_order's PP.last_plan scores)
--   B   the bid (PP.first_swing, PP.bid_card)
--   G   the fight plan (PP.fight_plan, PP.in_group_fight, PP.sure_kill_index,
--       PP.plan_verdict, PP.strikes_from)
--   P   the reposition (PP.reposition_moves) and the deploy draw (MAN_DEPLOY)
--   D   the deploy danger (PP.dp_danger) and the purchase (PP.dp_buy)
--   H   the hand plan: a doomed item bearer, Somber Surrender's fight
--   X   the opponent's answers (PP.opp_answers) and the burst cost
--
-- Every unit is a REAL CARD_DB row; positions are PLACED (said so at each
-- board). A stub replaces only a producer whose own rule is tested elsewhere
-- (said so where used).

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

local function scope(fn)
    H.reset()
    Engagement.update()
    return H.scope(fn)
end

---PP.round_order's per-unit plan scores for `list` (PP.last_plan).
local function plan(pk, list)
    H.reset()
    Engagement.update()
    PP.round_order(pk, list)
    return PP.last_plan
end

---Pin the reposition's planned direction for this round (PP.plan_dir).
local function pin(uid, x, z)
    PP.plan_dir[uid] = { round = State.round, pos = { x, 1, z }, game = State.units }
end

local function repos(uid)
    H.reset()
    Engagement.update()
    local l = PP.reposition_moves(uid)
    return l[1] and l[1].destination
end

---A tall region (blocks sight AND effect), the s100 shape.
local function tall(guid, poly)
    local cx, cz = 0, 0
    for _, p in ipairs(poly) do
        cx, cz = cx + p[1] / #poly, cz + p[2] / #poly
    end
    local fp = Geometry.make_footprint({ poly }, { cx, cz }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "S115 Tall " .. guid,
        position = { cx, 0, cz },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

local function near(a, b, eps)
    return math.abs(a - b) <= (eps or 1e-6)
end

-- ===========================================================================
-- R: the banded post
-- ===========================================================================

describe("S115 R: a band post's ring and dead band", function()
    -- Kills "banded ring POST_RING -> ring" (rr = ring * 3: an exact post's
    -- ring is 0, so every stand point collapsed onto the post).
    it("a blocked band post is searched from stand points POST_RING inches round it", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("e1", "player2", "Cabra Mauler", 10, -10) -- PLACED, far
        Bot.set_level("player1", "hard")
        local stands = {}
        -- every search fails, so the route tries each stand point in turn
        stub(Movement, "find_move_path", function(_, stand)
            table.insert(stands, stand)
            return nil
        end)
        local goal = PP.goal_at(5, 1, 0, "behind") -- PLACED: a band post 5" east
        assert.is_true(Bot.POST_BANDED.behind)
        Bot.route_moves("me", goal, {})
        assert.is_true(#stands >= 2, "searches: " .. #stands)
        assert.is_true(near(Movement.to_inches(dist(stands[1], goal.position)), 0), "the first stand is the post")
        for i = 2, #stands do
            local d = Movement.to_inches(dist(stands[i], goal.position))
            assert.is_true(near(d, Bot.TUNE.POST_RING), "stand " .. i .. " at " .. d)
        end
    end)

    -- Kills "POST_DEAD_BAND <= -> >" (also killed by s109).
    it("a unit inside POST_DEAD_BAND of a band post takes no step; one beyond it does", function()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("e1", "player2", "Cabra Mauler", 0, 28) -- PLACED, far
        Bot.set_level("player1", "hard")
        -- PLACED: 1" off (inside the 1.5" band, beyond the 0.5" floor)
        assert.are.equal(0, #Bot.sample_moves("me", PP.goal_at(1, 1, 0, "behind")))
        assert.is_true(#Bot.sample_moves("me", PP.goal_at(4, 1, 0, "behind")) > 0)
    end)
end)

-- ===========================================================================
-- F: the fire post
-- ===========================================================================

describe("S115 F: the fire post", function()
    -- PLACED: a Crossbowman (RNG 8) and a stationary target 12" east; a
    -- Mauler north-east whose charge reach covers the north end of the
    -- post arc but not its centre.
    local function board()
        card_unit("sh", "player1", "Citadel Crossbowman", 0, 0)
        card_unit("tg", "player2", "Arcane Sentinel", 12, 0)
        card_unit("mm", "player2", "Cabra Mauler", 14, 16)
        Bot.set_level("player1", "hard")
        activate("sh")
    end

    local function post()
        return scope(function()
            local snap = PP.snapshot()
            return PP.fire_post("sh", snap.by_uid.sh, snap, State.units.sh)
        end)
    end

    local function danger(x, z)
        return scope(function()
            local snap = PP.snapshot()
            local _, foes = PP.sides(snap, "sh", "player1")
            return PP.melee_danger(foes, x, z, R)
        end)
    end

    -- Kills "fire post safe-first sort inverted".
    it("a post out of every melee reach comes before one inside it", function()
        board()
        -- fixture: the arc's end (75 degrees north of the line) is inside the
        -- Mauler's reach; its centre is not
        local d = Movement.to_tts(R + R + 8 - 0.4)
        local a = math.rad(75)
        assert.is_true(danger(12 - d * math.cos(a), d * math.sin(a)) > 0)
        assert.are.equal(0, danger(12 - d, 0))
        local g = post()
        assert.is_truthy(g)
        assert.are.equal("fire", g.id)
        assert.are.equal(0, danger(g.position[1], g.position[3]))
    end)

    -- Kills "fire post sight nil -> fall back".
    it("no point that sees the target: no fire post (never the blind best)", function()
        board()
        assert.is_truthy(post(), "fixture: with sight there is a post")
        stub(Movement, "has_los_to_base", function()
            return { clear = false, blockers = { { kind = "unit" } } }
        end)
        assert.is_nil(post())
    end)
end)

-- ===========================================================================
-- M: the menu's fight priorities
-- ===========================================================================

describe("S115 M: the fight plan's place in the menu", function()
    -- PLACED: a Mauler in contact with an enemy Mauler. Every other plan_menu
    -- priority is keyed off so only the group_attack block can reorder; the
    -- producers (PP.sure_kill_index, PP.fight_of) are stubbed -- their own
    -- rules are tested in G below.
    local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "a", ap = 2 } }
    local function board()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 1.6, 0)
        Bot.set_level("player1", "hard")
        activate("a")
        off("player1", { "deny", "claim_tempo", "king_play", "race", "round_plan", "opp_answers" })
        return {
            { value = { action = "move", destination = { -3, 1, 0 } }, label = "move" },
            { value = { action = "attack", target_id = "e", attack_type = "melee" }, label = "attack e" },
        }
    end

    -- Kills "menu sure kill never fronts".
    it("a sure kill goes before a walk", function()
        local list = board()
        stub(PP, "sure_kill_index", function()
            return 2, 50
        end)
        stub(PP, "fight_of", function()
            return nil, nil
        end)
        local out = scope(function()
            return PP.plan_menu(d, "player1", list)
        end)
        assert.are.equal("attack e", out[1].label)
        assert.are.equal("move", out[2].label)
    end)

    -- Kills "menu fight target never fronts".
    it("the fight plan's target goes before a walk", function()
        local list = board()
        stub(PP, "sure_kill_index", function()
            return nil, 0
        end)
        stub(PP, "fight_of", function()
            return { target = "e", members = { "a" } }, 1
        end)
        local out = scope(function()
            return PP.plan_menu(d, "player1", list)
        end)
        assert.are.equal("attack e", out[1].label)
    end)
end)

describe("S115 M: the deny walk pays for what staying keeps", function()
    -- Kills "deny stay penalty sign". PLACED: a lone Mauler, the enemy far.
    -- Only the deny block runs (the other priorities keyed off); its
    -- producers are stubbed: a claimer blocker no menu answer reaches, one
    -- deny move worth 5, the move's verdict safe, staying worth 8.
    local function run()
        H.reset()
        Engagement.update()
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "a", ap = 2 } }
        local list = { { value = { action = "end" }, label = "end" } }
        return H.scope(function()
            return PP.plan_menu(d, "player1", list)
        end)
    end
    local function board()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 0, 25)
        Bot.set_level("player1", "hard")
        activate("a")
        off("player1", { "claim_tempo", "king_play", "race", "round_plan", "opp_answers", "group_attack" })
        stub(PP, "blockers", function()
            return { e = { stake = 10, kind = "claimer" } }
        end)
        stub(PP, "deny_moves", function()
            return { { destination = { 3, 1, 0 }, deny = 5 } }
        end)
        stub(PP, "commit", function(_, _, action)
            if action == "stay" then
                return { ok = true, survive = 1, risk = 0, gain = 8 }
            end
            return { ok = true, survive = 1, risk = 0, gain = 0 }
        end)
    end

    it("a deny walk worth less than staying is not inserted", function()
        board()
        local out = run()
        assert.are.equal(1, #out)
        assert.are.equal("end", out[1].label)
        -- (fixture: the old walk, plan_gaps off, takes it)
        off("player1", { "claim_tempo", "king_play", "race", "round_plan", "opp_answers", "group_attack", "plan_gaps" })
        out = run()
        assert.are.equal(2, #out)
        assert.are.equal("move", out[1].label)
    end)
end)

-- ===========================================================================
-- O: the round order's scores
-- ===========================================================================

describe("S115 O: the round plan's scores (PP.round_order)", function()
    -- PLACED throughout: a far own unit "fa" (14" off, no target) makes the
    -- list two long; the enemy stands 25" off unless said.

    -- Kills "urgent PLAN_BUFF sign".
    it("an urgent deny by kill is lifted PLAN_BUFF over its plan_gaps-off score", function()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("fa", "player1", "Valcarist Priest", -14, -14)
        card_unit("e", "player2", "Cabra Mauler", 0, 25)
        Bot.set_level("player1", "hard")
        -- the deny producer, stubbed: "a" removes the claimer by a kill
        stub(PP, "deny_options", function()
            return { { options = { { uid = "a", how = "kill" } } } }
        end)
        local on = plan("player1", { "fa", "a" }).a
        off("player1", { "plan_gaps" })
        local offv = plan("player1", { "fa", "a" }).a
        assert.is_true(near(offv, Bot.TUNE.PLAN_URGENT / 2), "off: the deny alone, " .. offv)
        assert.is_true(near(on - offv, Bot.TUNE.PLAN_BUFF), "on - off: " .. (on - offv))
    end)

    -- Kills "sure_v never".
    it("a near-sure kill from where it stands scores min(PLAN_URGENT / 2, p x kill value)", function()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        -- PLACED: a 2-health Berserker in contact (kill value over PLAN_SURE_MIN)
        card_unit("e", "player2", "Bloodfrenzy Berserker", 1.55, 0, { health = 2 })
        card_unit("fa", "player1", "Valcarist Priest", -14, -14)
        Bot.set_level("player1", "hard")
        local kv = Bot.kill_value("e", "player1", "a")
        local p = scope(function()
            local _, pk_ = H.plain("a", "e", "melee", H.plain_count("a", "melee", 2))
            return pk_
        end)
        assert.is_true(p >= Bot.TUNE.GA_SURE_P and p * kv >= Bot.TUNE.PLAN_SURE_MIN, "fixture")
        local s = plan("player1", { "fa", "a" }).a
        assert.is_true(near(s, math.min(Bot.TUNE.PLAN_URGENT / 2, p * kv)), "score " .. s)
        off("player1", { "plan_gaps" })
        assert.is_true(near(plan("player1", { "fa", "a" }).a, 0))
    end)

    -- Kills "PLAN_FRONT sign".
    it("a free front-class mover is lifted PLAN_FRONT (key group_advance)", function()
        card_unit("k", "player1", "Armored Revenant", 0, 0)
        card_unit("fa", "player1", "Valcarist Priest", -14, -14)
        card_unit("e", "player2", "Cabra Mauler", 0, 25)
        Bot.set_level("player1", "hard")
        assert.are.equal("front", PP.dp_class(PP.roles("k")))
        local on = plan("player1", { "fa", "k" }).k
        off("player1", { "group_advance" })
        local offv = plan("player1", { "fa", "k" }).k
        assert.is_true(near(on - offv, Bot.TUNE.PLAN_FRONT), "on - off: " .. (on - offv))
    end)

    -- Kills "S112 hold_live ungated".
    it("plan_gaps off: a stationary hold unit is never live -- the waiting + PLAN_LOW, held late", function()
        -- PLACED: an Arcane Sentinel (Overwatch: hold; no SPD) with two
        -- enemy Maulers 6" off -- both reach it, it is the one own striker,
        -- so the seat is waiting.
        card_unit("se", "player1", "Arcane Sentinel", 0, 0)
        card_unit("fa", "player1", "Cabra Mauler", -14, -14)
        card_unit("e1", "player2", "Cabra Mauler", 6, 0)
        card_unit("e2", "player2", "Cabra Mauler", 0, 6)
        Bot.set_level("player1", "hard")
        assert.is_true(PP.roles("se").hold)
        local T = Bot.TUNE
        -- on: the enemies can come within its reach -> live: no waiting move
        -- (a striker waits: - PLAN_LOW), and last (PLAN_LATE)
        assert.is_true(near(plan("player1", { "fa", "se" }).se, -T.PLAN_LOW + T.PLAN_LATE))
        off("player1", { "plan_gaps" })
        assert.is_true(near(plan("player1", { "fa", "se" }).se, T.PLAN_LOW + T.PLAN_LATE))
    end)

    -- Kills "S112 bid focus game".
    it("the bid focus counts only in the game it was made in", function()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("fa", "player1", "Valcarist Priest", -14, -14)
        card_unit("e", "player2", "Cabra Mauler", 0, 25)
        Bot.set_level("player1", "hard")
        local base = plan("player1", { "fa", "a" }).a
        PP.bid_focus_of.player1 = { uid = "a", round = State.round, game = PP.game_token() }
        assert.is_true(near(plan("player1", { "fa", "a" }).a - base, 2 * Bot.TUNE.PLAN_URGENT))
        PP.bid_focus_of.player1 = { uid = "a", round = State.round, game = "an earlier game" }
        assert.is_true(near(plan("player1", { "fa", "a" }).a, base))
    end)
end)

-- ===========================================================================
-- B: the bid
-- ===========================================================================

describe("S115 B: the bid's stake and card", function()
    -- Kills "swing focus inverted".
    it("the swing's focus is the own unit whose kill it is when no enemy kills first", function()
        -- PLACED: a Mauler in contact with a 1-health Tarok Beast, which
        -- cannot kill the 12-health Mauler in a swing.
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Tarok Beast", 1.55, 0, { health = 1 })
        Bot.set_level("player1", "hard")
        local s = scope(function()
            return PP.first_swing("player1")
        end)
        assert.is_true(s > 0)
        assert.are.equal("a", PP.last_swing_focus)
    end)

    -- Kills "claimant stake add sign".
    it("an own claimant an enemy can reach adds half its stake to the swing", function()
        -- PLACED: a Mauler claiming a husk, an enemy Mauler 9" off (it
        -- reaches the claimant, it kills nothing).
        card_unit("c", "player1", "Cabra Mauler", 0, 0)
        husk("h1", 1.6, 0)
        card_unit("e", "player2", "Cabra Mauler", 0, 9)
        Bot.set_level("player1", "hard")
        assert.are.equal(
            "h1",
            scope(function()
                return H.claimants().c
            end)
        )
        assert.is_false(scope(function()
            return PP.race("player1").losing
        end))
        local on = scope(function()
            return PP.first_swing("player1")
        end)
        off("player1", { "plan_gaps" })
        local offv = scope(function()
            return PP.first_swing("player1")
        end)
        assert.is_true(near(on - offv, 0.5 * PP.stake("player1")), "on - off: " .. (on - offv))
    end)

    -- The hand: REAL unit rows of echo 2, 3, 4, 5. The stake is stubbed
    -- (PP.first_swing, tested above) and so is PP.card_plan_worth (its own
    -- rule is not the lever here).
    local HAND = { "Cursehost Boar", "Citadel Crossbowman", "Arcane Sentinel", "Armored Revenant" }
    local function bid_board(swing, cpw)
        State.init()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 0, 20)
        Bot.set_level("player1", "hard")
        State.players.player1.hand = {}
        for _, n in ipairs(HAND) do
            assert(CARD_DB[n], n)
            table.insert(State.players.player1.hand, n)
        end
        stub(PP, "first_swing", function()
            return swing
        end)
        stub(PP, "card_plan_worth", function(_, name)
            return (cpw and cpw[name]) or 0
        end)
    end
    local function opp_hand(n)
        State.players.player2.hand = {}
        for k = 1, n do
            State.players.player2.hand[k] = "Cabra Mauler"
        end
    end
    local function cost(name)
        return tonumber(CARD_DB[name].echo_cost)
    end

    -- Kills "thin hand est +1".
    it("a thin opposing hand (2 cards) is read one lower than a 3-card hand", function()
        bid_board(1000)
        opp_hand(3)
        local c3 = PP.bid_card("player1", "holder")
        opp_hand(2)
        local c2 = PP.bid_card("player1", "holder")
        assert.is_truthy(c3)
        assert.is_truthy(c2)
        assert.are.equal(cost(c3) - 1, cost(c2))
    end)

    -- Kills "bid card_plan_worth sign".
    it("a card worth more later than the stake is not bid", function()
        bid_board(10)
        opp_hand(3)
        local first = PP.bid_card("player1", "challenger")
        assert.is_truthy(first, "fixture: a card is bid at stake 10")
        -- the same card, now worth 50 more later (over the stake of 10)
        bid_board(10, { [first] = 50 })
        opp_hand(3)
        local c = PP.bid_card("player1", "challenger")
        assert.is_truthy(c)
        assert.are_not.equal(first, c)
    end)

    -- Kills "worth_first sort inverted".
    it("the lower-worth card is bid before a cheaper one worth more", function()
        bid_board(1000, { ["Cursehost Boar"] = 10 })
        opp_hand(3)
        -- worth: the Boar 2 + 10 (+ need), the Crossbowman 3 (+ need) --
        -- the Crossbowman is the lower worth and its echo covers the bid
        assert.are.equal("Citadel Crossbowman", PP.bid_card("player1", "challenger"))
    end)
end)

-- ===========================================================================
-- G: the fight plan
-- ===========================================================================

describe("S115 G: the fight plan's thresholds", function()
    -- PLACED: a Mauler in contact with a full-health Knight: P(kill) ~ 0.04,
    -- the damage over GA_SUPERIOR of its health -- local superiority.
    local function lone_board()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Knight of Astaris", 1.55, 0)
        card_unit("z", "player1", "Cabra Mauler", -14, -14)
        Bot.set_level("player1", "hard")
    end

    -- Kills "fight superior false".
    it("local superiority without the kill is a fight", function()
        lone_board()
        local fp = scope(function()
            return PP.fight_plan("player1")
        end)
        assert.are.equal(1, #fp.fights)
        local f = fp.fights[1]
        assert.are.equal("e", f.target)
        assert.is_true(f.p_kill < Bot.TUNE.GA_KILL_P, "fixture: no likely kill")
    end)

    -- Kills "in_group_fight members >=1".
    it("a one-member fight is not a group fight", function()
        lone_board()
        -- S116 amendment: the live plan's read ("joint_commit" names no
        -- member of a one-member fight without a likely kill).
        Bot.TUNE_OFF.player1 = { joint_commit = true }
        local f = scope(function()
            return PP.fight_of("a")
        end)
        assert.is_truthy(f, "fixture: a is in a fight")
        assert.are.equal(1, #f.members)
        assert.is_true((f.solo_p or 0) < Bot.MAY_KILL_P)
        assert.is_false(scope(function()
            return PP.in_group_fight("a")
        end))
    end)

    -- Kills "sure_kill GA_SURE_P -> 0.99".
    it("an answer at P(kill) between GA_SURE_P and 0.99 is a sure kill", function()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        -- PLACED: a 5-health Tarok Beast in contact (P(kill) ~ 0.82)
        card_unit("e", "player2", "Tarok Beast", 1.55, 0, { health = 5 })
        Bot.set_level("player1", "hard")
        activate("a")
        local list = {
            { value = { action = "move", destination = { -3, 1, 0 } }, label = "move" },
            { value = { action = "attack", target_id = "e", attack_type = "melee" }, label = "attack e" },
        }
        local p = scope(function()
            return PP.answer_p_kill("a", list[2], "e", "melee", 2)
        end)
        assert.is_true(p >= Bot.TUNE.GA_SURE_P and p < 0.99, "fixture p " .. p)
        local i = scope(function()
            return PP.sure_kill_index("a", list, 2, "player1")
        end)
        assert.are.equal(2, i)
    end)

    -- Kills "S112 plan_verdict king never refused".
    it("a king joins a fight plan only when near-sure and survivable, or as safe as its bar", function()
        card_unit("k", "player1", "Sigrith Andravos", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 1.6, 0) -- PLACED, in contact
        Bot.set_level("player1", "hard")
        assert.is_true(PP.roles("k").king)
        -- the plan producer, stubbed (PP.fight_plan has its own tests): a
        -- plan below GA_KING_P, the king surviving 0.3 in it
        local f = { target = "e", members = { "k", "z" }, p_kill = 0.6, solo_p = 0.3, gain = 10, risk = 1 }
        f.survive = { k = 0.3 }
        stub(PP, "fight_of", function(uid)
            if uid == "k" then
                return f, 1
            end
            return nil, nil
        end)
        local function verdict(s)
            return scope(function()
                return PP.plan_verdict("k", State.units.k.position, "attack", "e", {
                    survive = s,
                    gain = 0,
                    risk = 0,
                    ok = false,
                })
            end)
        end
        assert.is_true(f.p_kill < Bot.TUNE.GA_KING_P and 0.3 < Bot.TUNE.COMMIT_KING_SURVIVE)
        assert.is_nil(verdict(0.3))
        f.survive.k = 0.8 -- over COMMIT_KING_SURVIVE: as safe as its bar
        local v = verdict(0.8)
        assert.is_truthy(v)
        assert.are.equal("fight plan (king)", v.reason)
    end)

    -- Kills "S112 strikes_from AP".
    it("the active unit strikes from a move's end only with an AP left after it", function()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Tarok Beast", 4, 0) -- PLACED
        Bot.set_level("player1", "hard")
        activate("a", 1)
        local contact = { 4 - Movement.to_tts(2 * R + 0.05), 1, 0 }
        assert.is_false(scope(function()
            return PP.strikes_from("a", contact, "e", "move")
        end))
        State.current_activation.ap = 2
        assert.is_true(scope(function()
            return PP.strikes_from("a", contact, "e", "move")
        end))
    end)
end)

-- ===========================================================================
-- P: the reposition and the deploy draw
-- ===========================================================================

describe("S115 P: the reposition (PP.reposition_moves)", function()
    -- A Cabra Mauler (SPD 6: cells at 6" and 3.6"). The round's direction is
    -- pinned through PP.plan_dir (this round, this game) unless said.
    before_each(function()
        PP.plan_dir = {}
    end)

    -- Kills "plan_dir round ignored".
    it("a direction planned in an earlier round is planned again", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 0, 28) -- PLACED
        Bot.set_level("player1", "hard")
        PP.plan_dir.m = { round = State.round - 1, pos = { 0, 1, -20 }, game = State.units }
        repos("m")
        local pd = PP.plan_dir.m
        assert.are.equal(State.round, pd.round)
        local g = Bot.move_goal("m")
        assert.is_true(near(dist(pd.pos, g.position), 0), "the new goal")
    end)

    -- Kills "reposition hold allowed".
    it("a hold unit is never repositioned (a mover on the same board is)", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 0, 28) -- PLACED
        Bot.set_level("player1", "hard")
        pin("m", 0, -20)
        assert.is_truthy(repos("m"), "fixture: the mover goes")
        State.init()
        card_unit("m", "player1", "Deadeye Archer", 0, 0) -- Persist: hold, SPD 6
        card_unit("e", "player2", "Cabra Mauler", 0, 28)
        Bot.set_level("player1", "hard")
        PP.plan_dir = {}
        pin("m", 0, -20)
        assert.is_true(PP.roles("m").hold)
        assert.is_nil(repos("m"))
    end)

    -- Kills "reposition margin sign".
    it("a cell must beat standing by MAN_MARGIN", function()
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 0, 28) -- PLACED
        Bot.set_level("player1", "hard")
        -- PLACED: the goal 2.1" east -- the best cell (3.6" east) is 1.5"
        -- from it, 0.6" better than here: purpose (>= 0.5") but under the
        -- margin (0.75")
        pin("m", 2.1, 0)
        assert.is_nil(repos("m"))
        pin("m", 3.0, 0) -- 1.8" better: it goes
        local d = repos("m")
        assert.is_truthy(d)
        assert.is_true(near(d[1], 3.6) and near(d[3], 0))
    end)

    -- Kills "reposition safe filter off".
    it("while any cell is safe, an unsafe one is never taken", function()
        -- PLACED: the enemy Mauler (charge reach 13) 14.8" north: here is
        -- 0.3" outside its reach; every cell closer to the goal (the enemy)
        -- is inside it, every safe cell is no closer.
        -- S129 amendment (engine S128): was 13.8" for a 12" reach; the charge
        -- reach is now 2 x SPD + melee reach (July 2026 rulebook p22 CHARGE step 2: "... and is able to get in melee
        -- reach with 2x [SPD].").
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 0, 14.8)
        Bot.set_level("player1", "hard")
        pin("m", 0, 14.8)
        assert.is_true(scope(function()
            return PP.safe_at("m", { 0, 1, 0 }) and not PP.safe_at("m", { 0, 1, 3.6 })
        end))
        assert.is_nil(repos("m"))
    end)

    -- Kills "reposition cover sign".
    it("a cell a tall region hides from the enemy scores MAN_COVER_W more", function()
        -- PLACED: the goal 20" east; an enemy Mauler at (18, 12) (every
        -- cell outside its reach, inside reach + 4). The straight-east
        -- cell is the best without cover; a thin tall wall 1.2" from the
        -- 22.5-degree cell, across its line to the enemy, hides that one.
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 18, 12)
        Bot.set_level("player1", "hard")
        pin("m", 20, 0)
        local E = State.units.e.position
        local function hidden(p)
            return Movement.has_loe_to_base(E, p, R).clear == false
        end
        local open = repos("m")
        assert.is_truthy(open)
        assert.is_true(near(open[1], 6) and near(open[3], 0), "fixture: east without the wall")
        local cx, cz = 6 * math.cos(math.rad(22.5)), 6 * math.sin(math.rad(22.5))
        local ux, uz = 18 - cx, 12 - cz
        local l = math.sqrt(ux * ux + uz * uz)
        ux, uz = ux / l, uz / l
        local wx, wz = cx + 1.2 * ux, cz + 1.2 * uz
        local px, pz = -uz, ux
        local a, t = 0.75, 0.1
        tall("T", {
            { wx + px * a + ux * t, wz + pz * a + uz * t },
            { wx - px * a + ux * t, wz - pz * a + uz * t },
            { wx - px * a - ux * t, wz - pz * a - uz * t },
            { wx + px * a - ux * t, wz + pz * a - uz * t },
        })
        assert.is_true(hidden({ cx, 1, cz }) and not hidden({ 6, 1, 0 }) and not hidden({ 0, 1, 0 }), "fixture")
        PP.plan_dir = {}
        pin("m", 20, 0)
        local d = repos("m")
        assert.is_truthy(d)
        assert.is_true(hidden(d), "the hidden cell")
    end)

    -- Kills "S112 repos ally gap off".
    it("no step that leaves the block (beyond SPD + FOLLOW_GAP of every ally, none can follow)", function()
        -- PLACED: an exhausted ally 5" behind (west); the goal 20" east.
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("al", "player1", "Cabra Mauler", -5, 0, { exhausted = true })
        card_unit("e", "player2", "Cabra Mauler", 0, 28)
        Bot.set_level("player1", "hard")
        pin("m", 20, 0)
        local d = repos("m")
        assert.is_truthy(d)
        local gap = Movement.to_inches(dist(d, State.units.al.position))
        assert.is_true(gap <= 6 + Bot.TUNE.FOLLOW_GAP + 1e-6, "ally gap " .. gap)
    end)

    -- Kills "S112 fallback threat <=".
    it("with every cell unsafe the fallback never steps into more reach than here", function()
        -- PLACED: Mauler e1 5" south reaches every cell and here; e2 16.5"
        -- east reaches the one cell that closes on the goal (3.6" east)
        -- but not here. The goal is 2.1" east (under the margin, so only
        -- the fallback could take that cell).
        card_unit("m", "player1", "Cabra Mauler", 0, 0)
        card_unit("e1", "player2", "Cabra Mauler", 0, -5)
        card_unit("e2", "player2", "Cabra Mauler", 16.5, 0)
        Bot.set_level("player1", "hard")
        pin("m", 2.1, 0)
        assert.is_true(scope(function()
            return not PP.safe_at("m", { 0, 1, 0 }) and not PP.safe_at("m", { 0, 1, 6 })
        end))
        assert.is_nil(repos("m"))
        -- without e2 the same cell is no more exposed than here: it goes
        State.units.e2 = nil
        PP.plan_dir = {}
        pin("m", 2.1, 0)
        local d = repos("m")
        assert.is_truthy(d)
        assert.is_true(near(d[1], 3.6) and near(d[3], 0))
    end)
end)

describe("S115 D: the deploy danger and the purchase", function()
    -- Kills "dp threatened 2 -> 3".
    it("a point two enemies reach, with no own striker there, is refused", function()
        -- PLACED: two Tarok Beasts 4" either side of the point; their summed
        -- expected damage (4.5) is under a Valcarist Priest's 8 health, so
        -- only the two-reach clause makes it threatened. The own Mauler is
        -- 20" off (no support there).
        card_unit("a", "player1", "Cabra Mauler", -14, -14)
        card_unit("e1", "player2", "Tarok Beast", 4, 0)
        card_unit("e2", "player2", "Tarok Beast", -4, 0)
        Bot.set_level("player1", "hard")
        local r = scope(function()
            local t = PP.threats("player1", { 0, 1, 0 }, R, { def = 11, hp = 8 })
            local _, refused = PP.dp_danger("player1", "Valcarist Priest", {}, { 0, 1, 0 }, R, false)
            return { n = #t.next, sum = t.sum_next, refused = refused }
        end)
        assert.are.equal(2, r.n, "fixture: two reach it")
        assert.is_true(r.sum < 8, "fixture: their damage does not kill")
        assert.is_true(r.refused)
    end)

    -- Kills "S112 B1 copy dropped".
    it("the cached deploy points are never handed out: each caller gets fresh tables", function()
        card_unit("a", "player1", "Cabra Mauler", -14, -14)
        Bot.set_level("player1", "hard")
        -- the uncached producer, stubbed (no deploy zone in this spec)
        stub(PP, "dp_points_raw", function()
            return { { 1, 1, 2 }, { 3, 1, 4 } }
        end)
        local first = scope(function()
            return PP.dp_points("player1", "Cabra Mauler", R)
        end)
        assert.are.equal(2, #first)
        first[1][1] = 99 -- a caller writes its copy (Bridge.place_unit keeps it)
        first[1].fwd = 1
        local again = scope(function()
            return PP.dp_points("player1", "Cabra Mauler", R)
        end)
        assert.are.same({ 1, 1, 2 }, again[1])
        assert.are_not.equal(first[1], again[1])
    end)

    -- Kills "dp_buy cost cap +5".
    it("the purchase never spends more echo than the seat has", function()
        card_unit("a", "player1", "Cabra Mauler", -14, -14)
        card_unit("e1", "player2", "Tarok Beast", 4, 0) -- PLACED
        Bot.set_level("player1", "hard")
        State.players.player1.echo = 5
        -- the board check, stubbed (no deploy zone in this spec): every set fits
        stub(PP, "dp_fits", function()
            return true, nil
        end)
        local out = scope(function()
            return PP.dp_buy("player1", {
                { card_name = "Cabra Mauler", echo_cost = 4 },
                { card_name = "Armored Revenant", echo_cost = 5 },
            })
        end)
        assert.is_true(#out >= 1, "fixture: something is bought")
        local spent = 0
        for _, n in ipairs(out) do
            spent = spent + tonumber(CARD_DB[n].echo_cost)
        end
        assert.is_true(spent <= 5, "spent " .. spent)
    end)
end)

describe("S115 P: a king ahead in the race takes no more exposed step", function()
    -- Kills "guard_ahead exposed inverted". PLACED: Sigrith (a king) alone,
    -- the enemy far; the seat 38 mastery to 10 (ahead, near 40). The verdict
    -- producer PP.commit is stubbed: the east step is more exposed than
    -- standing, the west step is not; neither claims anything.
    it("the exposed step is refused, the sheltered one kept", function()
        card_unit("me", "player1", "Sigrith Andravos", 0, 0)
        card_unit("e", "player2", "Cabra Mauler", 0, 28)
        State.players.player1.mastery = 38
        State.players.player2.mastery = 10
        Bot.set_level("player1", "hard")
        activate("me")
        assert.is_true(scope(function()
            return PP.race("player1").ahead
        end))
        local east, west = { 3, 1, 0 }, { -3, 1, 0 }
        stub(PP, "commit", function(_, point, action)
            local exposed = action == "move" and point[1] > 0
            return {
                ok = true,
                reason = "ok",
                gain = 0,
                risk = 0,
                survive = 1,
                danger_now = exposed and 1 or 0,
                danger_next = 0,
            }
        end)
        local goal = PP.goal_at(0, 1, -20, "behind")
        local moves = {
            { kind = "move", destination = east, remaining = 20, progress = 1, goal = goal },
            { kind = "move", destination = west, remaining = 20, progress = 1, goal = goal },
        }
        local out = scope(function()
            return PP.rank_moves("me", moves, 2)
        end)
        local seen = {}
        for _, m in ipairs(out) do
            seen[m.destination[1]] = true
        end
        assert.is_nil(seen[3], "the exposed step")
        assert.is_true(seen[-3] == true, "the sheltered step")
    end)
end)

describe("S115 P: the deploy draw of a waiting block (MAN_DEPLOY)", function()
    -- Kills "MAN_DEPLOY sign".
    it("a point d inches from the waiting block scores MAN_DEPLOY x (1 - d / 6) more", function()
        -- PLACED: the own Mauler at (0, -10), the enemy 24" north (the
        -- block waits); the point 2.83" from the block.
        card_unit("a", "player1", "Cabra Mauler", 0, -10)
        card_unit("e", "player2", "Cabra Mauler", 0, 14)
        Bot.set_level("player1", "hard")
        local ctx = { target = { 0, 1, 14 }, open = {}, own = { "a" }, foes = { "e" }, round = 3 }
        local p = { 2, 1, -8 }
        assert.is_true(scope(function()
            return PP.group_waiting("player1")
        end))
        local function score()
            return scope(function()
                return PP.dp_base_score("player1", "Valcarist Priest", {}, "back", p, R, ctx)
            end)
        end
        local on = score()
        off("player1", { "manoeuvre" })
        local offv = score()
        local dd = Movement.to_inches(math.sqrt(8))
        assert.is_true(near(on - offv, Bot.TUNE.MAN_DEPLOY * (1 - dd / 6)), "on - off: " .. (on - offv))
    end)
end)

describe("S115 H: the hand plan's item bearer and Somber Surrender", function()
    -- Kills "doomed item -1000 -> +0".
    it("an item's bearer that is about to die is ranked 1000 lower (key hand_plan)", function()
        -- PLACED: a 2-health Mauler between two Berserkers (engaged, under
        -- half health, likely gone: PP.doomed), a healthy one far off.
        card_unit("a", "player1", "Cabra Mauler", 0, 0, { health = 2 })
        card_unit("b", "player1", "Cabra Mauler", -14, -14)
        card_unit("e1", "player2", "Bloodfrenzy Berserker", 1.6, 0)
        card_unit("e2", "player2", "Bloodfrenzy Berserker", -1.6, 0)
        Bot.set_level("player1", "hard")
        local function scores()
            H.reset()
            Engagement.update()
            local out = {}
            for _, r in ipairs(Bot._M6S1.rank_targets("player1", "Spelleater Mask", { "a", "b" }, false)) do
                out[r.unit_id] = r.score
            end
            return out
        end
        assert.is_true(scope(function()
            return PP.doomed("a") and not PP.doomed("b")
        end))
        local on = scores()
        -- (S115's "place_check" key, where present, ranks a nearly-dead
        -- bearer 1000 lower too: off with it, so the difference is the
        -- doomed rule's alone)
        off("player1", { "hand_plan", "place_check" })
        local offv = scores()
        assert.is_true(near(on.a - offv.a, -1000), "doomed: " .. (on.a - offv.a))
        assert.is_true(near(on.b, offv.b))
    end)

    -- Kills "somber danger_next > -> <".
    it("Somber Surrender heals a recipient in enemy reach, not one out of every reach", function()
        -- PLACED: a 6-health Knight (kill value over the Tarok donor's), an
        -- enemy Mauler 9" off (it reaches the Knight next round, not now);
        -- the Tarok Beast donor far off.
        card_unit("r", "player1", "Knight of Astaris", 0, 0, { health = 6 })
        card_unit("d", "player1", "Tarok Beast", -14, -14)
        card_unit("e", "player2", "Cabra Mauler", 0, 9)
        Bot.set_level("player1", "hard")
        local function cast()
            return scope(function()
                return Bot._M7.CAST_PLANS["Somber Surrender"]("player1")
            end)
        end
        assert.is_true(scope(function()
            return PP.exposure("r", State.units.r.position).danger_next > 0
        end))
        local p = cast()
        assert.is_truthy(p)
        assert.are.same({ "d", "r" }, p.picks)
        -- PLACED: the enemy moved out of every reach -- no fight to change
        State.units.e.position = { 0, 1, 28 }
        assert.is_nil(cast())
    end)
end)

-- ===========================================================================
-- X: the opponent's answers, the burst
-- ===========================================================================

describe("S115 X: the opponent's answers and the Death Throes burst", function()
    -- Kills "opp faction == -> ~=".
    it("a prevention card counts only for a deck of its faction (the public Seeker)", function()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        Bot.set_level("player1", "hard")
        State.players.player2.hand = { "Cabra Mauler" }
        State.players.player2.echo = 3
        local ward = PP.PREVENT_CARDS["Ward of Valcaris"]
        assert.are.equal("Order of the Shattered Throne", CARD_DB["Ward of Valcaris"].faction)
        State.players.player2.seeker_card = "Sigrith Andravos" -- that faction
        assert.are.equal(
            ward.prevent,
            scope(function()
                return PP.opp_answers("player1").prevent
            end)
        )
        State.players.player2.seeker_card = "Thundersteps" -- Primal Blood
        assert.are.equal(
            0,
            scope(function()
                return PP.opp_answers("player1").prevent
            end)
        )
    end)

    -- Kills "spell_proof filter inverted".
    it("a spell is never aimed at a Spelleater Mask bearer while another enemy is offered", function()
        -- PLACED: two enemy Maulers; the masked one at 2 health (the
        -- Discharge's 2 damage kills it: the first choice but for the mask).
        card_unit("me", "player1", "Boneclaw Raider", -10, -10)
        card_unit("m", "player2", "Cabra Mauler", 10, 10, { health = 2 })
        card_unit("o", "player2", "Cabra Mauler", 12, 10)
        Bot.set_level("player1", "hard")
        assert.is_true(EffectRegistry.equip_attachment("m", "Spelleater Mask"))
        activate("me")
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player1", context = {} })
        Bot._cast_plan = { pk = "player1", card_name = "Liastrum Discharge" }
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = {
                card_name = "Liastrum Discharge",
                valid_targets = { { unit_id = "m" }, { unit_id = "o" } },
            },
        }
        H.reset()
        assert.are.same({ target_id = "o" }, Bot.choose(d))
        -- (fixture: key off, the kill on the masked one is first)
        off("player1", { "opp_answers" })
        H.reset()
        assert.are.same({ target_id = "m" }, Bot.choose(d))
    end)

    -- Kills "duplicate echo < -> >".
    it("Duplicate copies only an ally worth the spell (its echo at least the spell's 5)", function()
        -- PLACED: a Tarok Beast (2 echo) and a Knight of Astaris (5 echo),
        -- both with a copy in the deck.
        card_unit("me", "player1", "Boneclaw Raider", -10, -10)
        card_unit("t", "player1", "Tarok Beast", -6, -10)
        card_unit("k", "player1", "Knight of Astaris", -8, -6)
        card_unit("e", "player2", "Cabra Mauler", 12, 12)
        Bot.set_level("player1", "hard")
        State.players.player1.deck = { "Tarok Beast", "Knight of Astaris" }
        assert.are.equal(5, Spells.DEFINITIONS["Duplicate"].echo_cost)
        activate("me")
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player1", context = {} })
        Bot._cast_plan = { pk = "player1", card_name = "Duplicate" }
        local function pick(ids)
            local vt = {}
            for _, id in ipairs(ids) do
                table.insert(vt, { unit_id = id })
            end
            H.reset()
            return Bot.choose({
                type = "action_select_spell_target",
                player_key = "player1",
                context = { card_name = "Duplicate", valid_targets = vt },
            })
        end
        assert.are.same({ target_id = "k" }, pick({ "k" }), "fixture: the Knight is copied")
        local t = pick({ "t" })
        assert.is_true(t == nil or t.target_id ~= "t", "the Tarok is not worth a Duplicate")
        off("player1", { "plan_gaps" })
        assert.are.same({ target_id = "t" }, pick({ "t" }), "fixture: the old answer copies it")
    end)

    -- Kills "burst hp<=lvl -> >".
    it("the burst costs an own unit it kills its value at risk, else half a point a damage", function()
        -- PLACED: a Mauler in contact with a Cursehost Boar (Death Throes 3),
        -- an own Tarok Beast on the Boar's far side (in its 3").
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        card_unit("b", "player2", "Cursehost Boar", 1.55, 0)
        card_unit("t", "player1", "Tarok Beast", 3.1, 0)
        Bot.set_level("player1", "hard")
        local lvl = 3
        local function cost(hp)
            State.units.t.health = hp
            return scope(function()
                local _, p = H.plain("a", "b", "melee", 2)
                return { PP.burst_cost("a", "b", 2, "melee"), p, PP.value_at_risk("t") }
            end)
        end
        local low = cost(lvl)
        local c_low, p, var = low[1], low[2], low[3]
        assert.is_true(p > 0, "fixture: a kill chance")
        assert.is_true(near(c_low, p * (0.5 * lvl + var)), "hp = level dies: " .. c_low)
        local c_high = cost(lvl + 1)[1]
        assert.is_true(near(c_high, p * (0.5 * lvl + 0.5 * lvl)), "hp > level lives: " .. c_high)
    end)
end)
