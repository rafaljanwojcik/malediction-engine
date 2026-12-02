-- S115 (phase 3L step 9): the coordinator's probe round (idle activations,
-- backtracks, fewer shots) and the plan items.
--
--   A   key "answer_reach": opp_answers' strike back only when the defender
--       can attack the shooter from where it stands (Divine Retribution:
--       "that ally may perform an attack against that enemy")
--   K   key "no_backtrack": one goal per activation; no ordinary move walks
--       back along the activation's own step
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

local function first_action(list)
    local a = list[1]
    local v = a and type(a.value) == "table" and a.value
    return v and v.action or (a and a.value)
end

local function protected_board(kx, kz)
    card_unit("arc", "player2", "Deadeye Archer", 0, 0)
    card_unit("kn", "player1", "Knight of Astaris", kx, kz)
    card_unit("far", "player1", "Cabra Mauler", 14, -14, { exhausted = true })
    State._legacy_effects = State._legacy_effects or {}
    State._legacy_effects.player1 = { "Andravon's Protection", "Divine Retribution" }
    State.players.player1.hand = { "Healing Light", "Shield of Andravos" }
    Bot.set_level("player2", "hard")
end

-- ===========================================================================
-- A: the strike back needs a reach
-- ===========================================================================

describe("S115 A: a fully prevented shot is fed only when it can be struck back at", function()
    -- Probe round (8 headless Hard games): 10 of 25 idle activations were a
    -- shooter with a shot on the menu and End fronted by opp_answers, all
    -- against Sigrith's Andravon's Protection + Divine Retribution. PLACED:
    -- a Deadeye Archer (RNG 8, hit 3) 4.5" rim from a Knight of Astaris
    -- (melee only), the human holding two cards.
    after_each(function()
        State._legacy_effects.player1 = nil
    end)

    it("fixture: the shot is fully prevented and the knight cannot reach the archer", function()
        protected_board(0, 6)
        H.reset()
        H.scope(function()
            local oa = PP.opp_answers("player2")
            assert.are.equal(3, oa.prevent)
            assert.is_true(oa.strike_back)
            assert.is_true(PP.fully_prevented("arc", "kn", "attack", oa.prevent))
            assert.is_false(PP.strikes_back("arc", "kn", "attack"))
        end)
    end)

    it("old: End first; answer_reach: the shot first", function()
        protected_board(0, 6)
        activate("arc")
        assert.are.equal("attack", first_action(menu("arc")))
        off("player2", { "answer_reach" })
        assert.are.equal("end", first_action(menu("arc")))
    end)

    it("in contact the knight strikes back: the attack stays behind End", function()
        protected_board(0, 1.6)
        H.reset()
        H.scope(function()
            assert.is_true(PP.strikes_back("arc", "kn", "attack"))
        end)
        activate("arc")
        assert.are_not.equal("attack", first_action(menu("arc")))
    end)

    it("a shooting defender in its standing range strikes back at a shot", function()
        protected_board(0, 0)
        State.units.kn = nil
        card_unit("xb", "player1", "Citadel Crossbowman", 0, 6)
        H.reset()
        H.scope(function()
            assert.is_true(PP.strikes_back("arc", "xb", "attack"))
        end)
    end)

    it("Normal is unchanged (a Hard-only key)", function()
        protected_board(0, 6)
        Bot.set_level("player2", "normal")
        assert.is_false(Bot.tuned("player2", "answer_reach"))
    end)
end)

-- ===========================================================================
-- K: no out-and-back within one activation
-- ===========================================================================

describe("S115 K: one goal per activation, no step back along it", function()
    -- Probe round: 14 backtracks in 8 games; in 11 the second menu of the
    -- activation re-read a DIFFERENT goal (enemy -> block slot, block ->
    -- behind, fire -> kite, a husk refused then walked) and walked back.
    -- PLACED: a Cabra Mauler, an enemy far off (no threat this round).
    local function board()
        card_unit("me", "player1", "Cabra Mauler", 0, 0)
        card_unit("e1", "player2", "Cabra Mauler", 0, 28)
        Bot.set_level("player1", "hard")
    end

    it("the first goal of the activation holds while the unit cannot strike", function()
        board()
        activate("me")
        local ga = { kind = "post", id = "a", position = { 5, 1, 0 }, radius = 0 }
        local gb = { kind = "post", id = "b", position = { -5, 1, 0 }, radius = 0 }
        assert.are.equal(ga, PP.lock_goal("me", ga, false))
        assert.are.equal(ga, PP.lock_goal("me", gb, false), "the second read keeps the first goal")
        assert.are.equal(gb, PP.lock_goal("me", gb, true), "a unit that can strike takes the new goal")
        assert.are.equal(gb, PP.lock_goal("me", ga, false), "...and that goal is the new lock")
    end)

    it("a dead enemy goal is not kept", function()
        board()
        card_unit("e2", "player2", "Knight of Astaris", 10, 0)
        activate("me")
        local ge = { kind = "enemy", id = "e2", position = State.units.e2.position, radius = R }
        local gb = { kind = "post", id = "b", position = { -5, 1, 0 }, radius = 0 }
        PP.lock_goal("me", ge, false)
        State.units.e2.health = 0
        assert.are.equal(gb, PP.lock_goal("me", gb, false))
    end)

    it("a new activation locks afresh", function()
        board()
        activate("me")
        local ga = { kind = "post", id = "a", position = { 5, 1, 0 }, radius = 0 }
        local gb = { kind = "post", id = "b", position = { -5, 1, 0 }, radius = 0 }
        PP.lock_goal("me", ga, false)
        State.current_activation = { unit_id = "me", ap = 2 }
        assert.are.equal(gb, PP.lock_goal("me", gb, false))
    end)

    it("old: the step back is ranked; no_backtrack: it is cut", function()
        board()
        activate("me")
        H.reset()
        H.scope(function()
            PP.note_activation("me")
        end)
        -- the first move went 4" east; the menu now walks back to a post at
        -- the start
        State.units.me.position = { 4, 1, 0 }
        local g = PP.goal_at(0, 1, 0, "block")
        local function ranked()
            local mv = {
                { kind = "move", destination = { 0.5, 1, 0 }, progress = 3.5, remaining = 0.5, goal = g },
                { kind = "move", destination = { 4, 1, 3.5 }, progress = 0, remaining = 5, goal = g },
            }
            H.reset()
            local out = H.scope(function()
                return PP.rank_moves("me", mv, 1)
            end)
            for _, m in ipairs(out) do
                if dist(m.destination, { 0.5, 1, 0 }) < 0.01 then
                    return true
                end
            end
            return false
        end
        assert.is_false(ranked(), "no_backtrack: the walk back is cut")
        off("player1", { "no_backtrack" })
        assert.is_true(ranked(), "old: the walk back is ranked")
    end)
end)

-- ===========================================================================
-- P: the plan decides who claims
-- ===========================================================================

describe("S115 P: one cheapest claimer, only to a husk the seat holds", function()
    -- Play-test K G1 R2: "both Maulers then walked to the far corner around
    -- husk (-12,9). The Raider walked to husk (12,-9)". PLACED: four movers
    -- that all reach one husk this round, the enemy far off or near it.
    local function board()
        card_unit("rai", "player1", "Boneclaw Raider", -8, -6) -- 6 echo
        card_unit("cab", "player1", "Cabra Mauler", -9, -7) -- 4 echo
        card_unit("kn", "player1", "Knight of Astaris", -10, -9)
        card_unit("rev", "player1", "Armored Revenant", -11, -10)
        card_unit("e1", "player2", "Cabra Mauler", 12, 12)
        husk("h1", -2, -8)
        Bot.set_level("player1", "hard")
    end

    local function assign()
        H.reset()
        return H.scope(function()
            return H.assignment("player1")
        end)
    end

    it("fixture: every mover reaches the husk this round", function()
        board()
        H.reset()
        H.scope(function()
            for _, id in ipairs({ "rai", "cab", "kn", "rev" }) do
                assert.are.equal(1, H.eta(id, H.husk_gap(id, "h1")), id)
            end
        end)
    end)

    it("old: the nearest (the 6-echo Raider); plan_claims: the cheapest (the 4-echo Cabra)", function()
        board()
        local a = assign()
        assert.are.equal("h1", a.cab)
        assert.is_nil(a.rai)
        off("player1", { "plan_claims" })
        a = assign()
        assert.are.equal("h1", a.rai)
        assert.is_nil(a.cab)
    end)

    it("a husk where the claimer would stand alone in reach is not sent to", function()
        -- PLACED: one Raider near a husk, the rest of the army 14" back (it
        -- cannot support the claim point), three fresh enemies round the
        -- husk.
        card_unit("rai", "player1", "Boneclaw Raider", -2, -6)
        card_unit("kn", "player1", "Knight of Astaris", -14, -12)
        card_unit("rev", "player1", "Armored Revenant", -13, -14)
        husk("h1", 3, -8)
        card_unit("e2", "player2", "Knight of Astaris", 9, -8)
        card_unit("e3", "player2", "Bloodfrenzy Berserker", 7, -4)
        card_unit("e4", "player2", "Cabra Mauler", 8, -12)
        Bot.set_level("player1", "hard")
        H.reset()
        assert.is_true(
            H.scope(function()
                return (PP.alone("rai", { 1.8, 1, -7.6 }))
            end),
            "fixture: alone at the claim point"
        )
        assert.is_nil(assign().rai)
        off("player1", { "plan_claims" })
        assert.are.equal("h1", assign().rai, "old: the Raider walks to it")
    end)

    it("a contested husk the block supports keeps its (cheapest) claimer", function()
        board()
        card_unit("e2", "player2", "Knight of Astaris", 4, -8)
        H.reset()
        assert.is_false(
            H.scope(function()
                return PP.uncontested("cab", "h1")
            end),
            "fixture: contested"
        )
        assert.are.equal("h1", assign().cab)
    end)

    it("an enemy that has acted this round does not contest this round's claim", function()
        board()
        card_unit("e2", "player2", "Knight of Astaris", 4, -8, { exhausted = true })
        assert.are.equal("h1", assign().cab)
    end)

    it("behind in the race the 10 is worth the walk (PP.race)", function()
        card_unit("rai", "player1", "Boneclaw Raider", -2, -6)
        card_unit("kn", "player1", "Knight of Astaris", -14, -12)
        card_unit("rev", "player1", "Armored Revenant", -13, -14)
        husk("h1", 3, -8)
        card_unit("e2", "player2", "Knight of Astaris", 9, -8)
        card_unit("e3", "player2", "Bloodfrenzy Berserker", 7, -4)
        card_unit("e4", "player2", "Cabra Mauler", 8, -12)
        Bot.set_level("player1", "hard")
        State.players.player2.mastery = 35
        assert.are.equal("h1", assign().rai)
    end)

    it("a husk two rounds away is held only against every enemy's two-round reach", function()
        board()
        -- PLACED: the husk 20" off (eta 2 for SPD 6), an enemy 13" past it
        State.husks = {}
        husk("h2", 10, -8)
        State.units.e1.position = { 14, 1, 14 }
        H.reset()
        local held = H.scope(function()
            return PP.claim_ok("cab", "h2")
        end)
        assert.is_false(held)
        State.units.e1.position = { 14, 1, 40 }
        H.reset()
        assert.is_true(H.scope(function()
            return PP.claim_ok("cab", "h2")
        end))
    end)
end)

-- ===========================================================================
-- D: the denier is reserved
-- ===========================================================================

describe("S115 D: the sturdiest denier is kept for the claim", function()
    -- Play-test M G2 R2 / R5: the claim was given away with deniers in
    -- reach; R5 the one that went in died before the end phase. Rulebook
    -- 12: "No enemies are nearby the husk (within 1")". PLACED: an enemy
    -- Cabra standing at a husk (it claims at round end), a second enemy
    -- near; a wounded Knight 10.8" off (no charge: rim > 10), a fresh
    -- Revenant beside it.
    local function board(rev)
        card_unit("cl", "player2", "Cabra Mauler", 0, 0)
        card_unit("e2", "player2", "Cabra Mauler", 6, 6)
        husk("h1", 0, 1.6)
        card_unit("kn", "player1", "Knight of Astaris", 0, 12.3, { health = 10 })
        if rev then
            card_unit("rev", "player1", "Armored Revenant", -2.5, 12.3)
        end
        card_unit("far", "player1", "Citadel Crossbowman", -14, -14, { exhausted = true })
        Bot.set_level("player1", "hard")
    end

    local function deny_first()
        if not (State.current_activation and State.current_activation.unit_id == "kn") then
            activate("kn")
        end
        H.reset()
        local dm = H.scope(function()
            return PP.deny_moves("kn")[1]
        end)
        assert.is_table(dm, "fixture: the knight has a deny move")
        assert.are.equal("cl", dm.claim)
        local v = menu("kn")[1].value
        return type(v) == "table" and v.destination ~= nil and dist(v.destination, dm.destination) < 0.01
    end

    it("alone, the knight denies (the old answer, kept)", function()
        board(false)
        assert.is_true(deny_first())
        H.reset()
        local rl = H.scope(function()
            return { PP.reserved_denier("player1", "cl", "kn") }
        end)
        local res, last = rl[1], rl[2]
        assert.are.equal("kn", res)
        assert.is_true(last)
    end)

    it("old: the wounded knight walks in; late_deny: the fresh Revenant is kept for it", function()
        board(true)
        H.reset()
        local rl = H.scope(function()
            return { PP.reserved_denier("player1", "cl", "kn") }
        end)
        local res, last = rl[1], rl[2]
        assert.are.equal("rev", res)
        assert.is_false(last)
        assert.is_false(deny_first())
        off("player1", { "late_deny" })
        assert.is_true(deny_first())
    end)
end)

-- ===========================================================================
-- G: the block goes
-- ===========================================================================

describe("S115 G: the block waits one round, then goes", function()
    -- Probe round (2 headless Hard games, every activation): the block read
    -- gathered at 6 of 152 activation starts and the go flag never tripped,
    -- so a unit that could not strike walked to its slot all game. PLACED:
    -- the S114 B board (a three-unit block in its corner, an enemy pair).
    local function board()
        card_unit("cab", "player1", "Armored Revenant", -10, -10)
        card_unit("kn", "player1", "Knight of Astaris", -11.5, -9)
        card_unit("xb", "player1", "Citadel Crossbowman", -11, -12)
        card_unit("e1", "player2", "Cabra Mauler", 8, 8)
        card_unit("e2", "player2", "Knight of Astaris", 9.5, 7)
        Bot.set_level("player1", "hard")
    end

    local function goal_of(uid)
        H.reset()
        return H.scope(function()
            return PP.block_goal(uid, { kind = "enemy", position = State.units.e1.position, id = "e1" })
        end)
    end

    it("the first round of staging: the slot", function()
        board()
        assert.is_table(goal_of("cab"))
    end)

    it("old: the slot again next round; block_go: the block goes", function()
        board()
        -- S116 amendment: block_go's release (the joint commit replaces it)
        off("player1", { "joint_commit", "slot_follow" })
        goal_of("cab")
        State.round = 4
        assert.is_nil(goal_of("cab"))
        PP.reset_game_state()
        State.round = 3
        off("player1", { "block_go", "joint_commit", "slot_follow" })
        goal_of("cab")
        State.round = 4
        assert.is_table(goal_of("cab"))
    end)

    it("a block that went stages afresh for a new objective", function()
        board()
        off("player1", { "joint_commit", "slot_follow" })
        goal_of("cab")
        State.round = 4
        assert.is_nil(goal_of("cab"))
        State.round = 5
        State.units.e1.position = { -2, 1, 12 }
        State.units.e2.position = { -1, 1, 13 }
        assert.is_table(goal_of("cab"), "a new plan: one round of staging")
    end)

    it("a mover with an enemy in its reach counts as arrived", function()
        board()
        H.reset()
        H.scope(function()
            local snap = PP.snapshot()
            assert.is_false(PP.block_arrived("player1", snap.by_uid.cab))
        end)
        State.units.e1.position = { -2, 1, -10 }
        H.reset()
        H.scope(function()
            local snap = PP.snapshot()
            assert.is_true(PP.block_arrived("player1", snap.by_uid.cab))
        end)
    end)
end)

-- ===========================================================================
-- T: a spell that moves an own unit, an item on a dying unit
-- ===========================================================================

describe("S115 T: what moves or equips an own unit checks the end", function()
    -- Play-test M G1 R4: "Paxos cast Trample Through on Nariev -- shifted its
    -- own 9-hp ranged unit ... deeper into my army". PLACED: the only ally a
    -- Deadeye Archer (RNG 8), one enemy 4" away.
    it("old: the shooter is trampled into contact; place_check: no plan", function()
        card_unit("arc", "player2", "Deadeye Archer", 0, 0)
        card_unit("m1", "player1", "Cabra Mauler", 0, 4, { health = 3 })
        State.players.player2.hand = { "Trample Through" }
        State.players.player2.echo = 10
        Bot.set_level("player2", "hard")
        H.reset()
        local new = H.scope(function()
            return Bot._P.plan_trample("player2")
        end)
        off("player2", { "place_check" })
        H.reset()
        local old = H.scope(function()
            return Bot._P.plan_trample("player2")
        end)
        assert.is_truthy(old, "fixture: the old plan tramples the archer")
        assert.is_nil(new)
    end)

    -- Play-test K G2 R3: "Sacred Prayerbook ... was equipped on Dead-at-Arms
    -- with 4 HP. I killed it in R4 for 6 mastery". PLACED: the wounded unit
    -- (not engaged) two inches from two fresh enemies, a healthy one far off.
    it("an item is not put on a unit nearly dead where it stands", function()
        card_unit("daa", "player2", "Dead-at-Arms", 0, 0, { health = 4 })
        card_unit("ok", "player2", "Dead-at-Arms", -12, -12)
        card_unit("e1", "player1", "Cabra Mauler", 0, 4)
        card_unit("e2", "player1", "Bloodfrenzy Berserker", 3, 3)
        Bot.set_level("player2", "hard")
        local function score(uid)
            H.reset()
            local rows = H.scope(function()
                return Bot._M6S1.rank_targets("player2", "Sacred Prayerbook", { "daa", "ok" }, false)
            end)
            for _, r in ipairs(rows) do
                if r.unit_id == uid then
                    return r.score
                end
            end
        end
        H.reset()
        assert.is_true(H.scope(function()
            return PP.nearly_dead("daa")
        end))
        assert.is_false(
            H.scope(function()
                return PP.doomed("daa")
            end),
            "fixture: not engaged, so not the S111 'doomed' read"
        )
        local new = score("daa")
        off("player2", { "place_check" })
        local old = score("daa")
        assert.is_true(new <= old - 999)
    end)
end)

describe("S115 P2: a free claim is the assigned claimer's", function()
    it("old: the Raider walks to the free claim too; plan_claims: only the Cabra", function()
        card_unit("rai", "player1", "Boneclaw Raider", -8, -6)
        card_unit("cab", "player1", "Cabra Mauler", -9, -7)
        card_unit("e1", "player2", "Cabra Mauler", 12, 12)
        husk("h1", -2, -8)
        Bot.set_level("player1", "hard")
        activate("rai")
        local function free(uid)
            H.reset()
            return H.scope(function()
                return PP.free_husk(uid)
            end)
        end
        assert.is_nil(free("rai"))
        off("player1", { "plan_claims" })
        assert.are.equal("h1", free("rai"))
    end)
end)

describe("S115 R: a reinforcement of a staging block is placed for the plan", function()
    -- PLACED: the S114 B board; two candidate points for a fresh Cabra
    -- Mauler (a front), one at the stage and one 8" behind it.
    it("old: no stage term; plan_deploy: the point 8 inches off the stage pays 2.5", function()
        card_unit("cab", "player1", "Armored Revenant", -10, -10)
        card_unit("kn", "player1", "Knight of Astaris", -11.5, -9)
        card_unit("xb", "player1", "Citadel Crossbowman", -11, -12)
        card_unit("e1", "player2", "Cabra Mauler", 8, 8)
        card_unit("e2", "player2", "Knight of Astaris", 9.5, 7)
        Bot.set_level("player1", "hard")
        local function scores()
            H.reset()
            return H.scope(function()
                local plan = PP.block_plan("player1")
                assert.is_table(plan)
                local ctx = PP.dp_ctx("player1")
                local tags = PP.roles("cab")
                local at = { plan.sx, 1, plan.sz }
                local far = { plan.sx - 8 * plan.fx, 1, plan.sz - 8 * plan.fz }
                local a = PP.dp_base_score("player1", "Cabra Mauler", tags, "front", at, 0.75, ctx)
                local b = PP.dp_base_score("player1", "Cabra Mauler", tags, "front", far, 0.75, ctx)
                return a - b
            end)
        end
        -- S122 amendment: this board's stage lies inside the enemy's reach,
        -- where "deploy_stage" drops the pull; the pull itself is pinned here.
        off("player1", { "deploy_stage" })
        local new = scores()
        PP.reset_game_state()
        off("player1", { "plan_deploy", "deploy_stage" })
        local old = scores()
        assert.is_true(math.abs((new - old) - 0.5 * (8 - Bot.TUNE.BLOCK_GATHERED)) < 1e-6)
    end)
end)
