-- S106 (phase 3L step 3): ROLES IN PLAY. Owner, 2026-11-15: "the bot is not
-- using any of its units strategically according to their best strengths
-- ... it does not prioritise squishy enemies"; "knight of astaris is typical
-- tank/buffer which needs to stay in front and in range of other units,
-- warfront commander needs to stay in the middle".
--
--   A. PP.post_goal(uid, goal) -- the role-shaped move goal (key "post"):
--      shooters a firing position (and a kite after the shot), support the
--      point covering most allies behind the front, bodyguards within 1" of
--      their ward on the enemy side, carriers behind the front, Clumsy units
--      escort instead of walking to a far husk.
--   B. the action menu (keys "role_charge", "support_first"): a shooter /
--      support unit charges only to kill or deny; Pray / Heal / Battle Cry
--      before the support unit's own attack.
--   C. target choice (key "target_value"): Phasing, Tempest Scepter's friendly
--      fire, finish what you start, squishy first among equals.
--   D. self-harm (key "self_harm"): Protection's absorb weighs the absorber;
--      Fang of the Damned at 1 HP after the cost only for a king kill / win.
--   E. the cost of a Hard decision.
--
-- Every unit is a REAL CARD_DB row. S106_REPORT=1 prints the measured numbers.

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
local REPORT = os.getenv("S106_REPORT") ~= nil

local function report(...)
    if REPORT then
        print("S106_REPORT " .. string.format(...))
    end
end

local R = 0.75 -- every fixture base: the engine's fallback radius, explicit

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
    for _, att in ipairs(opts.attachments or {}) do
        local ok, why = EffectRegistry.equip_attachment(id, att)
        assert(ok, "fixture: cannot equip " .. att .. ": " .. tostring(why))
    end
    return id
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1, z }, active = true }
end

local function pt(x, z)
    return { x, 1, z }
end

local function dist(a, b)
    return math.sqrt((a[1] - b[1]) ^ 2 + (a[3] - b[3]) ^ 2)
end

---Rim inches between unit `a`'s base at point `p` and unit `b` where it stands.
local function rim_at(p, b)
    return dist(p, State.units[b].position) - 2 * R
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
    local d = {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
    Bot._sample_memo = {}
    local ok, list = pcall(Bot.action_answers, d)
    Bot._sample_memo = nil
    assert(ok, tostring(list))
    return list
end

local function labels(list)
    local out = {}
    for _, a in ipairs(list) do
        table.insert(out, tostring(a.label))
    end
    return out
end

local function has_label(list, word)
    for _, a in ipairs(list) do
        if a.label == word then
            return true
        end
    end
    return false
end

local function first_index(list, pred)
    for i, a in ipairs(list) do
        if pred(a) then
            return i
        end
    end
    return nil
end

local function is_kind(action)
    return function(a)
        local v = type(a.value) == "table" and a.value or nil
        return v ~= nil and v.action == action
    end
end

local function moves_of(list)
    local out = {}
    for _, a in ipairs(list) do
        local v = type(a.value) == "table" and a.value or nil
        if v and v.action == "move" then
            table.insert(out, v.destination)
        end
    end
    return out
end

---The least rim from a base at `p` to any enemy of `pk`.
local function nearest_enemy_rim(pk, p)
    local best = math.huge
    for _, u in pairs(State.units) do
        if u.owner ~= pk then
            best = math.min(best, dist(p, u.position) - 2 * R)
        end
    end
    return best
end

local NEW_KEYS = { post = true, role_charge = true, support_first = true, target_value = true, self_harm = true }

local function keys_off(pk, extra)
    local t = {}
    for k in pairs(NEW_KEYS) do
        t[k] = true
    end
    for k in pairs(extra or {}) do
        t[k] = true
    end
    Bot.TUNE_OFF[pk] = t
end

local function post_of(uid, goal)
    local g
    H.reset()
    H.scope(function()
        g = PP.post_goal(uid, goal or Bot.move_goal(uid))
    end)
    return g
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
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- ===========================================================================
-- keys
-- ===========================================================================

describe("S106 keys", function()
    it("the five keys are on at Normal and Hard, off at Easy and under TUNE_OFF", function()
        Bot.set_level("player2", "hard")
        Bot.set_level("player1", "easy")
        for k in pairs(NEW_KEYS) do
            assert.is_true(Bot.tuned("player2", k), k)
            assert.is_false(Bot.tuned("player1", k), k)
            assert.is_string(Bot.TUNE_SWITCH_OF[k], k)
        end
        Bot.TUNE_OFF.player2 = { post = true }
        assert.is_false(Bot.tuned("player2", "post"))
    end)
end)

-- ===========================================================================
-- A. the post
-- ===========================================================================

-- Game 4 R2 (phase_3l_games.md): the Sigrith group in the centre, the
-- Thundersteps deck around (-12, -3). PLACED: every Thundersteps unit but the
-- Mauler (the note gives only "my six units").
local function game4_r2()
    card_unit("x4", "player2", "Citadel Crossbowman", 1.7, 5.9)
    card_unit("x2", "player2", "Citadel Crossbowman", 2.3, 4.1)
    card_unit("x3", "player2", "Citadel Crossbowman", 4.6, 5.5)
    card_unit("sig", "player2", "Sigrith Andravos", 6.3, 6.0)
    card_unit("rev", "player2", "Armored Revenant", 4.4, 9.2)
    card_unit("pri", "player2", "Valcarist Priest", 7.9, 4.5)
    card_unit("mau", "player1", "Cabra Mauler", -9.8, -0.2)
    card_unit("ts", "player1", "Thundersteps", -12.0, 3.0)
    card_unit("b1", "player1", "Tarok Beast", -11.0, -4.0)
    card_unit("b2", "player1", "Tarok Beast", -13.5, 0.5)
    card_unit("raid", "player1", "Boneclaw Raider", -9.0, -6.0)
    card_unit("tot", "player1", "Primal Totem", -14.0, -3.0)
end

describe("S106 A: the post", function()
    it("(a) game 4 R2: the Crossbowman moves to a firing position and never charges", function()
        game4_r2()
        activate("x4")
        for _, lvl in ipairs({ "hard", "normal" }) do
            Bot.set_level("player2", lvl)
            -- S129 amendment (engine S128): this pins S106's post read, so
            -- without S116's "joint_commit". Every charge reach grew by the
            -- unit's melee reach (July 2026 rulebook p22 CHARGE step 2: "...
            -- and is able to get in melee reach with 2x [SPD]."), and with no
            -- commit this round the joint filter now refuses the walk into the
            -- Thundersteps group's reach (as S112 M3 and S107 amended for it).
            Bot.TUNE_OFF.player2 = { joint_commit = true }
            local g = post_of("x4")
            assert.is_truthy(g, lvl .. ": a shooter has a post")
            assert.are.equal("post", g.kind)
            report(
                "(a) %s post (%.2f, %.2f) rim to mau %.2f",
                lvl,
                g.position[1],
                g.position[3],
                rim_at(g.position, "mau")
            )
            assert.is_true(nearest_enemy_rim("player2", g.position) <= 8 + 0.01, "the post is in RNG of a target")
            assert.is_true(dist(g.position, State.units.x4.position) <= 6 + 0.01, "reachable this activation")
            local list = menu("x4")
            report("(a) %s menu: %s", lvl, table.concat(labels(list), " | "))
            assert.is_nil(first_index(list, is_kind("charge")), lvl)
            local mv = moves_of(list)[1]
            assert.is_truthy(mv, lvl .. ": a move is offered")
            assert.are.equal("move", list[1].label, lvl)
            assert.is_true(nearest_enemy_rim("player2", mv) <= 8 + 0.05, lvl .. ": the move ends in range")
        end
    end)

    it("(a) game 4 R3: after its shot with 1 AP left the Crossbowman never steps toward the enemy", function()
        -- PLACED: the Thundersteps group around (-13, 2), 5" from (-8.9, 4.9).
        card_unit("x3", "player2", "Citadel Crossbowman", -8.9, 4.9)
        card_unit("sig", "player2", "Sigrith Andravos", 2.0, 6.0)
        card_unit("ts", "player1", "Thundersteps", -13.5, 3.5)
        card_unit("b1", "player1", "Tarok Beast", -13.0, 0.0)
        card_unit("raid", "player1", "Boneclaw Raider", -15.0, -1.0)
        card_unit("tot", "player1", "Primal Totem", -16.0, -4.0)
        activate("x3", 1)
        State.current_activation.ranged_attacks = 1
        Bot.set_level("player2", "hard")
        local start = nearest_enemy_rim("player2", State.units.x3.position)
        local list = menu("x3")
        report("(a) R3 menu: %s", table.concat(labels(list), " | "))
        for _, m in ipairs(moves_of(list)) do
            assert.is_true(nearest_enemy_rim("player2", m) >= start - 0.01, "a step toward the enemy")
        end
        local mv = moves_of(list)[1]
        assert.is_truthy(mv, "it kites away")
        assert.is_true(nearest_enemy_rim("player2", mv) > start + 1, "the kite gains distance")
        keys_off("player2")
        local old = moves_of(menu("x3"))
        if old[1] then
            report("(a) R3 old first move rim %.2f (start %.2f)", nearest_enemy_rim("player2", old[1]), start)
        end
    end)

    it("(c) the Warfront Commander's post covers the most allies, behind the front", function()
        -- Own line on z = 0 facing the enemy at z = +12; the Commander 10" back.
        for i, x in ipairs({ -6, -3, 0, 3, 6 }) do
            card_unit("o" .. i, "player2", "Armored Revenant", x, 0)
        end
        card_unit("cmd", "player2", "Warfront Commander", 8, -10)
        card_unit("e1", "player1", "Cabra Mauler", -2, 14)
        card_unit("e2", "player1", "Cabra Mauler", 2, 14)
        Bot.set_level("player2", "hard")
        local g = post_of("cmd")
        assert.is_truthy(g)
        local covered = 0
        for i = 1, 5 do
            if rim_at(g.position, "o" .. i) <= 6 then
                covered = covered + 1
            end
        end
        report("(c) post (%.2f, %.2f) covers %d", g.position[1], g.position[3], covered)
        assert.is_true(covered >= 4, "covers " .. covered)
        assert.is_true(g.position[3] < -1, "behind the front")
    end)

    it("(d) the Knight of Astaris's post is within 1 inch of the shooter it covers, on the enemy side", function()
        card_unit("xb", "player2", "Citadel Crossbowman", 0, 0)
        card_unit("kn", "player2", "Knight of Astaris", -6, -4)
        card_unit("e1", "player1", "Cabra Mauler", 0, 14)
        Bot.set_level("player2", "hard")
        local g = post_of("kn")
        assert.is_truthy(g)
        report("(d) post (%.2f, %.2f) rim to xb %.2f", g.position[1], g.position[3], rim_at(g.position, "xb"))
        assert.is_true(rim_at(g.position, "xb") <= 1, "within 1 inch of its ward")
        assert.is_true(g.position[3] > 0, "on the enemy side")
    end)

    it("(e) a Clumsy Tarok Beast assigned a far husk escorts when a claimer exists", function()
        card_unit("beast", "player2", "Tarok Beast", 2, -12)
        card_unit("claw", "player2", "Boneclaw Raider", -12, 9)
        husk("h1", 12, -12)
        husk("h2", -12, 12)
        card_unit("e1", "player1", "Cabra Mauler", 10, 12)
        Bot.set_level("player2", "hard")
        local function goal0()
            local g0
            H.reset()
            H.scope(function()
                g0 = H.move_goal("beast")
            end)
            return g0
        end
        -- With the key off Hard sends the Beast to h1 (to contest it)...
        Bot.TUNE_OFF.player2 = { post = true }
        local g0 = goal0()
        assert.are.equal("husk", g0 and g0.kind, "fixture: the old Hard sends the Beast to a husk")
        Bot.TUNE_OFF = {}
        -- ... with it on the Beast is not paired with an uncontested husk...
        local g1 = goal0()
        assert.is_false(g1 ~= nil and g1.kind == "husk" and g1.id == "h1", "no uncontested husk for a Clumsy unit")
        -- ... and given h1 anyway, its post is the escort.
        local g = post_of("beast", g0)
        report("(e) goal %s (%.2f, %.2f)", tostring(g and g.kind), g and g.position[1] or 0, g and g.position[3] or 0)
        assert.is_truthy(g)
        assert.are_not.equal("husk", g.kind)
        assert.is_true(dist(g.position, State.units.claw.position) < dist(g.position, State.husks.h1.position))
    end)

    it("(e2) the husk a Clumsy unit no longer takes goes to a unit that can claim it", function()
        card_unit("beast", "player2", "Tarok Beast", 2, -12)
        -- Exhausted: its pairing costs one activation more (ASSIGN_FRESH_FIRST),
        -- so the old pairing prefers the Beast's contest.
        card_unit("claw", "player2", "Boneclaw Raider", -12, -12, { exhausted = true })
        husk("h1", 12, -12)
        card_unit("e1", "player1", "Cabra Mauler", 10, 12)
        Bot.set_level("player2", "hard")
        local function assigned()
            local a
            H.reset()
            H.scope(function()
                a = H.assignment("player2")
            end)
            return a
        end
        Bot.TUNE_OFF.player2 = { post = true }
        local old = assigned()
        assert.are.equal("h1", old.beast, "fixture: the old pairing gives h1 to the Beast")
        assert.is_nil(old.claw)
        -- S115: plan_claims off -- the Raider is two rounds from the husk and
        -- the enemy's two-round reach covers it, so the plan holds it back;
        -- this test pins S106's pairing only.
        Bot.TUNE_OFF = { player2 = { plan_claims = true } }
        local new = assigned()
        assert.is_nil(new.beast)
        assert.are.equal("h1", new.claw)
    end)

    it("(e') a Clumsy unit keeps a husk it contests against an enemy that can claim it soon", function()
        card_unit("beast", "player2", "Tarok Beast", 2, -12)
        card_unit("claw", "player2", "Boneclaw Raider", -12, 9)
        husk("h1", 12, -12)
        card_unit("e1", "player1", "Cabra Mauler", 14, -6)
        Bot.set_level("player2", "hard")
        local g = post_of("beast", { position = State.husks.h1.position, radius = 0.4, kind = "husk", id = "h1" })
        -- nil = no post: the husk goal stands.
        assert.is_nil(g)
    end)

    it("(f) a relic carrier that just claimed stands behind its front, not at the next husk", function()
        card_unit("car", "player2", "Armored Revenant", 6, -6, { attachments = { "Everkeep Reliquary" } })
        card_unit("kn", "player2", "Knight of Astaris", 1, 0)
        card_unit("rev", "player2", "Armored Revenant", -3, 0)
        husk("h2", 14, 2)
        card_unit("e1", "player1", "Cabra Mauler", 0, 12)
        card_unit("e2", "player1", "Cabra Mauler", 4, 12)
        Bot.set_level("player2", "hard")
        local g = post_of("car", { position = State.husks.h2.position, radius = 0.4, kind = "husk", id = "h2" })
        assert.is_truthy(g)
        report("(f) post (%.2f, %.2f)", g.position[1], g.position[3])
        assert.are_not.equal("husk", g.kind)
        local front_z = math.min(State.units.kn.position[3], State.units.rev.position[3])
        assert.is_true(g.position[3] < front_z, "behind the front line")
        assert.is_true(dist(g.position, State.husks.h2.position) > 6)
    end)

    it("a support unit standing at a husk it can claim keeps the husk (the claim is right)", function()
        card_unit("pri", "player2", "Valcarist Priest", 14, 0.3)
        husk("husk_3", 14, -1)
        card_unit("sig", "player2", "Sigrith Andravos", 6, 6)
        card_unit("foe", "player1", "Cabra Mauler", -6, -6)
        Bot.set_level("player2", "hard")
        local goal = { position = State.husks.husk_3.position, radius = 0.4, kind = "husk", id = "husk_3" }
        local g = post_of("pri", goal)
        -- nil = no post: the husk goal stands.
        assert.is_nil(g)
    end)
end)

-- ===========================================================================
-- B. the menu
-- ===========================================================================

describe("S106 B: the role-aware menu", function()
    it("(b) a Valcarist Priest prays / heals before it shoots, and never charges", function()
        card_unit("pri", "player2", "Valcarist Priest", 0, 0)
        card_unit("kn", "player2", "Knight of Astaris", 2, 2, { health = 6 })
        card_unit("rev", "player2", "Armored Revenant", -2, 2)
        card_unit("mau", "player1", "Cabra Mauler", 0, 6)
        card_unit("b1", "player1", "Tarok Beast", 6, 10)
        activate("pri")
        for _, lvl in ipairs({ "hard", "normal" }) do
            Bot.set_level("player2", lvl)
            local list = menu("pri")
            report("(b) %s: %s", lvl, table.concat(labels(list), " | "))
            local sk = first_index(list, function(a)
                return a.label == "skill Pray" or a.label == "skill Heal kn"
            end)
            local at = first_index(list, is_kind("attack"))
            assert.is_truthy(sk, lvl .. ": Pray or Heal offered")
            assert.is_true(at == nil or sk < at, lvl .. ": support before the shot")
            -- Pray leads too (two allies in 6 inches: the bar), not only Heal.
            local pr = first_index(list, function(a)
                return a.label == "skill Pray"
            end)
            assert.is_truthy(pr, lvl .. ": Pray offered with two allies in 6 inches")
            assert.is_true(at == nil or pr < at, lvl .. ": Pray before the shot")
            assert.is_nil(first_index(list, is_kind("charge")), lvl)
            keys_off("player2")
            local old = menu("pri")
            report("(b) %s old: %s", lvl, table.concat(labels(old), " | "))
            Bot.TUNE_OFF = {}
        end
    end)

    it("a supported shooter's charge onto a full-HP enemy is dropped (role_charge), kept with the key off", function()
        card_unit("xb", "player2", "Citadel Crossbowman", -6, 0)
        card_unit("mau", "player1", "Cabra Mauler", 5, 0)
        card_unit("f1", "player2", "Muq'Tovor, Bodybreaker", 2, 3)
        card_unit("f2", "player2", "Bloodfrenzy Berserker", 2, -3)
        activate("xb")
        Bot.set_level("player2", "hard")
        Bot.TUNE_OFF.player2 = { lone_charge = true }
        local list = menu("xb")
        report("role_charge on: %s", table.concat(labels(list), " | "))
        assert.is_false(has_label(list, "charge mau"))
        Bot.TUNE_OFF.player2 = { lone_charge = true, role_charge = true }
        assert.is_true(has_label(menu("xb"), "charge mau"), "fixture: the charge is legal")
    end)

    it("a Heal goes to the most valuable wounded ally (the Seeker), not the most wounded one", function()
        card_unit("pri", "player2", "Valcarist Priest", 0, 0)
        card_unit("kn", "player2", "Knight of Astaris", 2, 2, { health = 4 })
        card_unit("sig", "player2", "Sigrith Andravos", -2, 2, { health = 15 })
        card_unit("far", "player1", "Cabra Mauler", 0, 20)
        activate("pri")
        Bot.set_level("player2", "hard")
        local list = menu("pri")
        report("heal by value: %s", table.concat(labels(list), " | "))
        assert.is_true(has_label(list, "skill Heal sig"))
        Bot.TUNE_OFF.player2 = { support_first = true }
        assert.is_true(has_label(menu("pri"), "skill Heal kn"), "fixture: the old pick is the most wounded")
    end)

    it("a swarm unit does not charge a fresh enemy; it charges one already engaged with a friend", function()
        card_unit("beast", "player2", "Tarok Beast", -8, 0)
        card_unit("m1", "player1", "Cabra Mauler", 8, 4)
        card_unit("m2", "player1", "Cabra Mauler", 8, -4)
        card_unit("fr", "player2", "Muq'Tovor, Bodybreaker", 9.6, -4)
        activate("beast")
        Bot.set_level("player2", "hard")
        Bot.TUNE_OFF.player2 = { lone_charge = true }
        local list = menu("beast")
        report("swarm: %s", table.concat(labels(list), " | "))
        assert.is_false(has_label(list, "charge m1"))
        assert.is_true(has_label(list, "charge m2"))
    end)
end)

-- ===========================================================================
-- C. target choice
-- ===========================================================================

describe("S106 C: target choice", function()
    local function first_attack_target(list)
        local i = first_index(list, is_kind("attack"))
        return i and list[i].value.target_id
    end

    it("(g) a Phasing unit loses to a normal unit of the same DEF and HP", function()
        card_unit("pri", "player2", "Valcarist Priest", 0, 0)
        -- Shade: 3 echo, DEF 11, HP 10, POW 3/1, Phasing; Disgraced Kinship:
        -- 3 echo, DEF 11, HP 10, POW 3/1 -- the same kill value.
        card_unit("a_shade", "player1", "Umberland Shade", -3, 4)
        card_unit("b_beast", "player1", "Disgraced Kinship", 3, 4)
        activate("pri")
        for _, lvl in ipairs({ "hard", "normal" }) do
            Bot.set_level("player2", lvl)
            local list = menu("pri")
            report("(g) phasing %s: %s", lvl, table.concat(labels(list), " | "))
            assert.are.equal("b_beast", first_attack_target(list), lvl)
        end
    end)

    it("(g) a Tempest Scepter shot through an own unit worth more than the gain is refused", function()
        card_unit("ingor", "player2", "In'Gor, the Spiritbound", 0, 0, { attachments = { "Tempest Scepter" } })
        card_unit("claw", "player2", "Boneclaw Raider", 0, 4)
        card_unit("shade", "player1", "Umberland Shade", 0, 9)
        card_unit("other", "player1", "Stitched Corpse", 7, 6)
        activate("ingor")
        for _, lvl in ipairs({ "hard", "normal" }) do
            Bot.set_level("player2", lvl)
            local list = menu("ingor")
            report("(g) tempest %s: %s", lvl, table.concat(labels(list), " | "))
            assert.is_false(has_label(list, "attack shade"), lvl)
            assert.is_true(has_label(list, "attack other"), lvl)
            Bot.TUNE_OFF.player2 = { target_value = true }
            assert.is_true(has_label(menu("ingor"), "attack shade"), lvl .. ": fixture: the shot is legal")
            Bot.TUNE_OFF = {}
        end
    end)

    it("(g) a 1-hp enemy worth 8 in reach beats a full-HP tank", function()
        card_unit("muq", "player2", "Muq'Tovor, Bodybreaker", 0, 0)
        card_unit("a_gate", "player1", "Gateway Guardian", 1.6, 0)
        card_unit("b_rap", "player1", "Bloodfeast Raptor", 0, 1.6, { health = 1 })
        activate("muq")
        for _, lvl in ipairs({ "hard", "normal" }) do
            Bot.set_level("player2", lvl)
            local list = menu("muq")
            report("(g) 1-hp %s: %s", lvl, table.concat(labels(list), " | "))
            assert.are.equal("b_rap", first_attack_target(list), lvl)
        end
    end)

    it("finish what you start: among two equal targets, the one a friend can finish this round", function()
        card_unit("xb", "player2", "Citadel Crossbowman", 0, -6)
        -- Two equal Dead-at-Arms at 6 hp; only d2 has an unactivated own
        -- Muq'Tovor beside it.
        card_unit("d1", "player1", "Dead-at-Arms", -4, 0, { health = 6 })
        card_unit("d2", "player1", "Dead-at-Arms", 4, 0, { health = 6 })
        card_unit("muq", "player2", "Muq'Tovor, Bodybreaker", 6, 1)
        activate("xb")
        Bot.set_level("player2", "hard")
        local list = menu("xb")
        report("finish: %s", table.concat(labels(list), " | "))
        assert.are.equal("d2", first_attack_target(list))
        Bot.TUNE_OFF.player2 = { target_value = true }
        assert.are.equal("d1", first_attack_target(menu("xb")), "fixture: the old tie goes to d1")
    end)

    it("squishy first among equals: a shooter ranks above a front body at the same kill value", function()
        card_unit("xb", "player2", "Citadel Crossbowman", 0, -6)
        -- Knight (front, DEF 13) vs Akhenzan (bodyguard / shooter, DEF 13):
        -- both 12 hp at full, cost 5 vs 7; equal health, shot from the same range.
        card_unit("a_kn", "player1", "Armored Revenant", -3, 0, { health = 8 })
        card_unit("b_x", "player1", "Citadel Crossbowman", 3, 0)
        activate("xb")
        Bot.set_level("player2", "normal")
        local list = menu("xb")
        report("squishy normal: %s", table.concat(labels(list), " | "))
        assert.are.equal("b_x", first_attack_target(list))
    end)
end)

-- ===========================================================================
-- D. self-harm
-- ===========================================================================

describe("S106 D: self-harm guards", function()
    local function absorb(pk)
        local d = {
            type = "damage_absorb",
            player_key = pk,
            context = { target_id = "mau", bearer_id = "ex", damage = 5 },
        }
        local list
        H.reset()
        list = Bot.SPECIFIC.damage_absorb(d)
        return list
    end

    it("(h) a 6-hp relic carrier does not absorb 5 for a 1-hp 4-echo unit", function()
        card_unit("ex", "player2", "Truestone Exemplar", 0, 0, { health = 6, attachments = { "Veilpiercer" } })
        card_unit("mau", "player2", "Cabra Mauler", 1.6, 0, { health = 1 })
        card_unit("e1", "player1", "Bloodfrenzy Berserker", 0, 6)
        card_unit("e2", "player1", "Tarok Beast", 4, 6)
        Bot.set_level("player2", "hard")
        assert.are.equal(0, #absorb("player2"))
        Bot.TUNE_OFF.player2 = { self_harm = true }
        assert.are.equal(1, #absorb("player2"), "fixture: the old rule absorbs")
    end)

    it("(h2) above the floor, a threatened carrier still refuses when its expected loss beats the ward", function()
        card_unit("ex", "player2", "Truestone Exemplar", 0, 0, { health = 9, attachments = { "Veilpiercer" } })
        card_unit("mau", "player2", "Cabra Mauler", 1.6, 0, { health = 1 })
        card_unit("e1", "player1", "Bloodfrenzy Berserker", 0, 3)
        card_unit("e2", "player1", "Muq'Tovor, Bodybreaker", -3, 0)
        card_unit("e3", "player1", "Tarok Beast", 0, -3)
        Bot.set_level("player2", "hard")
        assert.are.equal(0, #absorb("player2"))
    end)

    it("(h3) at the floor with no enemy near, a carrier still keeps its health for a cheaper ward", function()
        card_unit("ex", "player2", "Truestone Exemplar", 0, 0, { health = 6, attachments = { "Veilpiercer" } })
        card_unit("mau", "player2", "Cabra Mauler", 1.6, 0, { health = 1 })
        Bot.set_level("player2", "hard")
        assert.are.equal(0, #absorb("player2"))
    end)

    it("(h') a healthy bodyguard still absorbs a lethal hit on a valuable ward", function()
        card_unit("ex", "player2", "Truestone Exemplar", 0, 0)
        card_unit("mau", "player2", "Sigrith Andravos", 1.6, 0, { health = 4 })
        card_unit("e1", "player1", "Tarok Beast", 0, 8)
        Bot.set_level("player2", "hard")
        assert.are.equal(1, #absorb("player2"))
    end)

    it("(i) Fang of the Damned at 4 HP: never for a non-kill, and a cheap kill is not worth 1 HP", function()
        card_unit(
            "me",
            "player2",
            "Bloodfrenzy Berserker",
            0,
            0,
            { health = 4, attachments = { "Fang of the Damned" } }
        )
        card_unit("full", "player1", "Gateway Guardian", 1.6, 0)
        activate("me")
        Bot.set_level("player2", "hard")
        local S2 = Bot._M6S2
        local relics =
            { { kind = "attack", relic_name = "Fang of the Damned", button_id = "fang", attack_type = "melee" } }
        assert.is_nil(S2.fang_pick("me", relics), "a non-kill")
        State.units.full = nil
        card_unit("cheap", "player1", "Stitched Corpse", 1.6, 0, { health = 1 })
        assert.is_nil(S2.fang_pick("me", relics), "a 2-echo kill at 1 HP after")
        Bot.TUNE_OFF.player2 = { self_harm = true }
        assert.is_truthy(S2.fang_pick("me", relics), "fixture: the old rule takes the kill")
    end)
end)

-- ===========================================================================
-- R. folded in from the step-2 review
-- ===========================================================================

describe("S106 R: step-2 review fixes", function()
    -- S129 amendment (engine S128): these boards were built on the Stitched
    -- Corpse's charge reach of 2 x SPD = 6"; it is now 2 x SPD + melee reach
    -- = 7" (July 2026 rulebook p22 CHARGE step 2: "... and is able to get in
    -- melee reach with 2x [SPD]."), which the shooter's 6" step no longer
    -- clears. The Corpse's effective SPD is set to 2.5 here (2 x 2.5 + 1 =
    -- 6"), so each board keeps its question.
    local function slow_corpse()
        local real = Combat.effective_stat
        stub(Combat, "effective_stat", function(uid, stat, ...)
            if uid == "sc" and stat == "spd" then
                return 2.5
            end
            return real(uid, stat, ...)
        end)
    end

    local function hazard(guid, cx, cz, half, level)
        Terrain.register_terrain({
            guid = guid,
            card_name = "S106 Hazard " .. guid,
            position = { cx, 0, cz },
            radius = half,
            regions = {},
            skills = { { name = "Hazardous", level = level or 1 } },
        })
    end

    it("finding 1: an engaged 1-HP shooter never shifts or steps onto a lethal Hazardous landing", function()
        card_unit("me", "player2", "Citadel Crossbowman", 0, 0, { health = 1 })
        card_unit("sc", "player1", "Stitched Corpse", 1.6, 0)
        hazard("hz", -8, 0, 2.5, 3)
        slow_corpse()
        activate("me")
        Bot.set_level("player2", "hard")
        local list = menu("me")
        report("R hazard: %s", table.concat(labels(list), " | "))
        local left = 0
        for _, a in ipairs(list) do
            local v = type(a.value) == "table" and a.value or nil
            if v and (v.action == "shift" or v.action == "move") then
                left = left + 1
                assert.are.equal(0, Bot.hazard_at(v.destination, R), v.action .. " onto the hazard")
            end
        end
        -- Every landing out of the Corpse's reach is on the hazard (west), so
        -- no leave is offered at all: it fights where it stands.
        report("R hazard: %d leave answers", left)
        -- With the hazard key off the old sort walks onto it.
        Bot.TUNE_OFF.player2 = { hazard = true }
        local old = menu("me")
        local v = type(old[1].value) == "table" and old[1].value or nil
        report("R hazard old first: %s", tostring(old[1].label))
        assert.is_truthy(
            v and v.destination and Bot.hazard_at(v.destination, R) > 0,
            "fixture: the old answer lands wet"
        )
    end)

    it("finding 1: a healthy shooter's leave prefers a dry landing to a wet one (the hazard in the sort)", function()
        card_unit("me", "player2", "Citadel Crossbowman", 0, 0)
        card_unit("sc", "player1", "Stitched Corpse", 1.6, 0)
        hazard("hz", -8, 0, 2.5, 3)
        slow_corpse()
        activate("me")
        Bot.set_level("player2", "hard")
        local list = menu("me")
        report("R hazard healthy: %s", table.concat(labels(list), " | "))
        local v = type(list[1].value) == "table" and list[1].value or nil
        assert.is_truthy(v and (v.action == "shift" or v.action == "move"), "it leaves")
        assert.are.equal(0, Bot.hazard_at(v.destination, R), "a dry landing")
        Bot.TUNE_OFF.player2 = { hazard = true }
        local old = menu("me")
        local ov = type(old[1].value) == "table" and old[1].value or nil
        assert.is_truthy(ov and ov.destination and Bot.hazard_at(ov.destination, R) > 0, "fixture: old lands wet")
    end)

    it("finding 2: the leave and dance searches pass a node cap", function()
        local caps = {}
        stub(
            Movement,
            "validate_move",
            (function(orig)
                return function(uid, dest, opts)
                    table.insert(caps, opts and opts.node_cap or false)
                    return orig(uid, dest, opts)
                end
            end)(Movement.validate_move)
        )
        card_unit("me", "player2", "Citadel Crossbowman", 0, 0)
        card_unit("sc", "player1", "Stitched Corpse", 1.6, 0)
        activate("me", 1)
        slow_corpse()
        Bot.set_level("player2", "hard")
        menu("me")
        assert.is_true(#caps >= 1)
        for _, c in ipairs(caps) do
            assert.is_truthy(c, "an uncapped validate_move")
        end
        -- The dance point's own calls.
        caps = {}
        State.current_activation = nil
        State.units = {}
        card_unit("me", "player2", "Armored Revenant", -12, 0)
        card_unit("mau", "player1", "Cabra Mauler", 6, 0)
        H.reset()
        H.scope(function()
            PP.dance_point("me", { destination = pt(-6, 0), goal = { position = pt(6, 0) } })
        end)
        assert.is_true(#caps >= 1)
        for _, c in ipairs(caps) do
            assert.are.equal(Bot.TUNE.LEAVE_NODE_CAP, c)
        end
    end)
end)

-- ===========================================================================
-- E. cost
-- ===========================================================================

describe("S106 E: the cost of a Hard decision", function()
    it("a 12-unit board: the action menu with the step-3 keys on vs off", function()
        local foes = { "Cabra Mauler", "Tarok Beast", "Citadel Crossbowman", "Boneclaw Raider", "Armored Revenant" }
        local mine = { "Knight of Astaris", "Citadel Crossbowman", "Valcarist Priest", "Warfront Commander" }
        for i = 1, 6 do
            card_unit("f" .. i, "player1", foes[(i - 1) % #foes + 1], -10 + 4 * i, 10)
            card_unit("o" .. i, "player2", mine[(i - 1) % #mine + 1], -10 + 4 * i, -10)
        end
        Bot.set_level("player2", "hard")
        local function timed(uid, n)
            State.current_activation = nil
            State.units[uid].exhausted = false
            activate(uid)
            local t0 = os.clock()
            for _ = 1, n do
                menu(uid)
            end
            return (os.clock() - t0) / n
        end
        local rows = {}
        for _, uid in ipairs({ "o1", "o2", "o3", "o4" }) do
            keys_off("player2")
            local off = timed(uid, 3)
            Bot.TUNE_OFF = {}
            local on = timed(uid, 3)
            table.insert(rows, string.format("%s %.1f/%.1f", State.units[uid].card_name, off * 1000, on * 1000))
            assert.is_true(on < 2.0, "a Hard decision took " .. on .. " s")
        end
        report("E cost (ms off/on): %s", table.concat(rows, "; "))
    end)
end)
