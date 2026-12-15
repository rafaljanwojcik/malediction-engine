-- S89 (Stage 3 milestone 4, policy stages P2-P4): the HARD level wired into
-- the bot's decisions, and the S89 defect fixes (every level).
--
-- Every unit is a REAL CARD_DB row (stats through Bridge._map_card_stats):
--   Cabra Mauler        DEF 11, HP 12, ACC 3, POW 3/2, SPD 6, echo 4 (Wild Strike)
--   Boneclaw Raider     DEF 12, HP 12, ACC 2, POW 4/2, SPD 6, echo 6
--   Knight of Astaris   DEF 13, HP 12, ACC 2, POW 4/2, SPD 5, echo 5
--   Behemoth Khuyakine  DEF 12, HP 14, ACC 4, POW 5/2, SPD 4, echo 6 (Resistance 1)
--   Citadel Crossbowman DEF 11, HP  8, ACC 3, POW 3/1, SPD 6, RNG 8, echo 3 (Reload)
--   Cursehost Boar      DEF 11, HP  6, ACC 1, POW 3/1, SPD 8, echo 2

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

-- S107 (amended): the step-4 keys re-rank NORMAL's order and menu too (the
-- round plan, deny). The fixtures below that pin Normal's pre-S107 answer read
-- it with those keys off; the Hard rule under test is then read as shipped.
local S107_OFF = {
    deny = true,
    claim_tempo = true,
    king_play = true,
    round_plan = true,
    bid_stake = true,
    cast_commit = true,
    race = true,
    next_risk = true,
}
local function pre_s107(pk, fn)
    local prev = Bot.TUNE_OFF[pk]
    Bot.TUNE_OFF[pk] = S107_OFF
    local ok, res = pcall(fn)
    Bot.TUNE_OFF[pk] = prev
    assert(ok, res)
    return res
end

local PRISTINE_EVENTS = Events.snapshot()

local MAULER = "Cabra Mauler"
local RAIDER = "Boneclaw Raider"
local KNIGHT = "Knight of Astaris"
local BEHEMOTH = "Behemoth Khuyakine"
local CROSSBOW = "Citadel Crossbowman"
local BOAR = "Cursehost Boar"

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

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

local function activate(uid)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function menu(uid)
    return {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
end

---The answers' labels.
local function labels(list)
    local out = {}
    for _, a in ipairs(list) do
        table.insert(out, tostring(a.label))
    end
    return out
end

local function husk(id, pos)
    State.husks[id] = { guid = "g_" .. id, position = pos, active = true }
end

before_each(function()
    _tts_mock.snapshot()
    -- S109: this file pins the S81 / S89 deploy answers (staging list and
    -- placement points): the S109 deploy / buy plans are off here.
    Bot.TUNE_OFF =
        { player1 = { buy_plan = true, deploy_plan = true }, player2 = { buy_plan = true, deploy_plan = true } }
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
    State.round = 2
    State.initiative = "player2"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player1.mastery = 0
    State.players.player2.mastery = 0
    Bot.stop()
    UI_Decision.hide()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bot.eval_reset()
    Bot._levels = {}
    for k in pairs(Bot._level_hits) do
        Bot._level_hits[k] = nil
    end
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    Bot.TUNE_OFF = {}
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

---The menu's labels for the active unit at seat `pk`'s level.
local function menu_labels(uid)
    return labels(Bot.decision_answers(menu(uid)))
end

local function index_of(list, word)
    for i, w in ipairs(list) do
        if w == word then
            return i
        end
    end
    return nil
end

---D1 board: Raider (p2) between a 6-HP Mauler (DEF 11, echo 4) and a 7-HP
---Knight (DEF 13, echo 5); p2 at 35 mastery, so ONLY the Knight kill
---reaches 40 with a lead.
local function win_kill_board()
    card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("mauler", "player1", { 1.6, 1, 0 }, MAULER, 6)
    card_unit("knight", "player1", { -1.6, 1, 0 }, KNIGHT, 7)
    State.players.player2.mastery = 35
    activate("me")
end

-- =========================================================================
describe("S89 D1 -- Hard targets by value, not by lowest HP", function()
    it("Normal hits the lowest HP; Hard takes the kill that wins the game", function()
        win_kill_board()
        local n = menu_labels("me")
        assert.is_true(index_of(n, "attack mauler") < index_of(n, "attack knight"), "Normal: lowest HP first")
        Bot.set_level("player2", "hard")
        local h = menu_labels("me")
        assert.are.equal("attack knight", h[1], "Hard: the winning kill first")
    end)

    it("with no win on the board Hard finishes the damaged target", function()
        win_kill_board()
        State.players.player2.mastery = 0
        Bot.set_level("player2", "hard")
        assert.are.equal("attack mauler", menu_labels("me")[1])
    end)
end)

-- =========================================================================
describe("S89 D2 -- a Hard husk holder does not walk off its husk", function()
    local function board()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 0, 1, 9 }, MAULER)
        husk("h1", { -1.6, 1, -0.6 }) -- in claim range, off the charge line
        activate("me")
    end

    it("Normal charges off the husk; Hard drops the charge and holds", function()
        board()
        local n = menu_labels("me")
        assert.is_not_nil(index_of(n, "charge foe"), "fixture: Normal offers the charge")
        Bot.set_level("player2", "hard")
        local h = menu_labels("me")
        assert.is_nil(index_of(h, "charge foe"))
        assert.is_nil(index_of(h, "move"))
        assert.is_not_nil(index_of(h, "end activation"))
    end)

    it("the Hard move goal of a holder is the husk it holds", function()
        board()
        Bot.set_level("player2", "hard")
        local g = Bot.move_goal("me")
        assert.are.equal("husk", g.kind)
        assert.are.equal("h1", g.id)
    end)
end)

-- =========================================================================
describe("S89 D3 -- Hard activation order", function()
    it("the unit with the winning kill activates before Normal's first pick", function()
        card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("mauler", "player1", { 1.6, 1, 0 }, MAULER, 6)
        card_unit("b", "player2", { 0, 1, 12 }, RAIDER)
        card_unit("knight", "player1", { 1.6, 1, 12 }, KNIGHT, 7)
        State.players.player2.mastery = 35
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        local n = pre_s107("player2", function()
            return Bot.unit_order("player2")
        end)
        Bot.set_level("player2", "hard")
        -- Isolate D3: Normal's own key reads Bot.move_goal, which is Hard's
        -- for a Hard seat; with the Hard goal off only the re-rank differs.
        Bot.HARD.OFF.goal = true
        finally(function()
            Bot.HARD.OFF.goal = nil
        end)
        local h = Bot.unit_order("player2")
        assert.are.equal("a", n[1], "fixture: Normal starts with a")
        assert.are.equal("b", h[1], "Hard: the game-winning attack first")
    end)
end)

-- =========================================================================
describe("S89 D4 -- the Hard move goal shares the husks out", function()
    it("two units do not go to the same husk (Normal sends both to the nearest)", function()
        card_unit("u1", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("u2", "player2", { 0, 1, 2 }, RAIDER)
        card_unit("foe", "player1", { -14, 1, -14 }, MAULER)
        husk("near", { 6, 1, 1 })
        husk("far", { 9, 1, 8 })
        assert.are.equal("near", Bot.move_goal("u1").id)
        assert.are.equal("near", Bot.move_goal("u2").id)
        Bot.set_level("player2", "hard")
        local h1, h2 = Bot.move_goal("u1"), Bot.move_goal("u2")
        assert.are.equal("husk", h1.kind)
        assert.are.equal("husk", h2.kind)
        assert.are_not.equal(h1.id, h2.id)
    end)

    it("a relic carrier keeps fighting (the measured S89 default; the retreat is a switch)", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 4, 1, 0 }, BOAR)
        table.insert(State.units.me.attachments, "Boots of Celerity")
        assert.are.equal("relic", CARD_DB["Boots of Celerity"].card_type, "fixture: a real relic")
        assert.are.equal("foe", Bot.move_goal("me").id)
        Bot.set_level("player2", "hard")
        assert.are.equal("foe", Bot.move_goal("me").id, "CAREFUL_RETREAT off: 75.5% vs 69.0% on")
        Bot.HARD.CAREFUL_RETREAT = true
        finally(function()
            Bot.HARD.CAREFUL_RETREAT = false
        end)
        assert.are.equal("retreat", Bot.move_goal("me").kind, "the switch still works")
    end)
end)

-- =========================================================================
describe("S89 D6 -- the Hard echo reserve counts next round's income", function()
    it("cheapest unit 6: Normal keeps 6, Hard keeps 6 - ECHO_FORMULA(round + 1)", function()
        State.players.player2.hand = { RAIDER }
        State.round = 2
        assert.are.equal(6, Bot.echo_reserve("player2"))
        Bot.set_level("player2", "hard")
        assert.are.equal(0, Bot.echo_reserve("player2"), "6 - min(3 * 2, 10)")
        State.round = 1
        assert.are.equal(6 - Config.ECHO_FORMULA(2), Bot.echo_reserve("player2"))
    end)
end)

-- =========================================================================
describe("S89 D7b -- Hard reinforces at a forward anchor near an open husk", function()
    it("round 2: Hard deploys beside the anchor at the husk; Normal in its corner zone", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        local c = Config.DEPLOYMENT_CORNERS[4]
        card_unit("anchor", "player2", { 0, 1, 0 }, RAIDER)
        husk("h", { 4, 1, 0 })
        State.round = 2
        State.deploy_state =
            { staged = { player2 = { { card_name = MAULER, echo_paid = 4, drop_position = { 0, 1, 0 } } } } }
        local d = { type = "deploy_place", player_key = "player2", context = {} }
        local n = Bot.decision_answers(d)
        assert.is_true(#n > 0, "fixture: Normal has zone points")
        local np = n[1].value.position
        assert.is_true(math.abs(np[1] - c[1]) < 7 and math.abs(np[3] - c[3]) < 7, "Normal: in its corner zone")
        Bot.set_level("player2", "hard")
        local h = Bot.decision_answers(d)
        local hp = h[1].value.position
        assert.is_true(hp[1] > 1.5 and math.abs(hp[3]) < 0.5, "Hard: at the anchor, on the husk side")
        assert.is_true(Bridge.validate_placement("player2", hp, nil, MAULER) and true or false)
    end)
end)

-- =========================================================================
describe("S89 D8 -- Hard damage-spell targets by kill value", function()
    it("two kills: Normal takes the lower HP, Hard the costlier unit", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("boar", "player1", { 0, 1, 6 }, BOAR, 6)
        card_unit("knight", "player1", { 6, 1, 0 }, KNIGHT, 9)
        activate("me")
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Unmake", valid_targets = { "boar", "knight" }, max_targets = 1 },
        }
        menu_labels("me") -- syncs the activation (a new one drops stale plans)
        Bot._cast_plan = { pk = "player2", card_name = "Unmake", harmful = true }
        assert.are.same(
            { "target boar", "target knight", "generic" },
            labels(Bot.decision_answers(d)),
            "Normal: lowest HP"
        )
        Bot.set_level("player2", "hard")
        Bot._cast_plan = { pk = "player2", card_name = "Unmake", harmful = true }
        assert.are.equal("target knight", labels(Bot.decision_answers(d))[1], "Hard: the 5-echo kill")
    end)
end)

-- =========================================================================
describe("S89 D9 -- Hard skill targets by attack_score", function()
    it("Wild Strike: the Resistance unit is not chased (Normal ties on HP and takes it by id)", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("a_beh", "player1", { 1.9, 1, 0 }, BEHEMOTH, 6)
        card_unit("b_raid", "player1", { -1.6, 1, 0 }, RAIDER, 6)
        activate("me")
        local d = {
            type = "action_select_skill_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                skill_name = "Wild Strike",
                valid_targets = { "a_beh", "b_raid" },
                max_targets = 1,
                min_targets = 1,
            },
        }
        menu_labels("me") -- syncs the activation (a new one drops stale plans)
        local function plan()
            Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Wild Strike" }
        end
        plan()
        assert.are.equal("target a_beh", labels(Bot.decision_answers(d))[1], "Normal: HP tie, id")
        Bot.set_level("player2", "hard")
        plan()
        assert.are.equal("target b_raid", labels(Bot.decision_answers(d))[1], "Hard: Resistance 1 blunts every swing")
    end)
end)

-- =========================================================================
describe("S89 D10 -- Hard Cleave / granted attacks by value", function()
    it("Cleave: Normal the lowest HP, Hard the winning kill", function()
        win_kill_board()
        local d = {
            type = "cleave_attack",
            player_key = "player2",
            context = { unit_id = "me", targets = { "mauler", "knight" } },
        }
        assert.are.equal("cleave mauler", labels(Bot.decision_answers(d))[1])
        Bot.set_level("player2", "hard")
        assert.are.equal("cleave knight", labels(Bot.decision_answers(d))[1])
    end)

    it("a granted attack: the same", function()
        win_kill_board()
        local d = {
            type = "action_granted_attack_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                targets = {
                    { unit_id = "mauler", attack_type = "melee" },
                    { unit_id = "knight", attack_type = "melee" },
                },
            },
        }
        assert.are.equal("granted attack mauler", labels(Bot.decision_answers(d))[1])
        Bot.set_level("player2", "hard")
        assert.are.equal("granted attack knight", labels(Bot.decision_answers(d))[1])
    end)
end)

-- =========================================================================
-- Fix round 1, M3: GOLDEN fingerprints. spec/helpers/s89_golden.lua builds
-- representative s81 / s82 / s85 boards and records Normal's answers. The
-- values below were produced by running that helper (a throwaway busted spec
-- that dofile's it and writes each fingerprint to a file) against the
-- ORIGINAL lua/bot.lua -- the repo's file at 7e6b0ed, copied read-only into a
-- scratch tree (scratchpad/m4/bgold) -- and pasted here verbatim. The S89
-- fixes are accounted for explicitly: Reload (fix_reload differs, annotated),
-- the charge door (s81_charge_pick: unchanged, the door accepts both landings
-- here), the terrain fine pass (switched off inside s85_terrain, whose coarse
-- prefix is unchanged).
local GOLDEN = {
    -- ORIGINAL: "attack foe|end activation|generic" -- the second Reload shot the
    -- engine refuses. S89 Reload fix: no attack, so the charge / moves follow.
    fix_reload = "charge foe@0.00,3.49|move@0.00,3.00|move@-1.50,2.60|move@1.50,2.60|end activation|generic",
    -- S129 (engine S128): ORIGINAL "charge t|charge o|charge t|generic|...".
    -- The fallback "charge o" is gone: the landing (0, 7) lies on the line to
    -- t, and o's base (centre 1.5" off that line) is not met by the ray from
    -- the charger -- July 2026 rulebook p12, Charge: "If the charging unit's
    -- base is unable to reach the target without leaving the traced LoS, then
    -- the unit cannot make a charge against that enemy." (the door refuses o
    -- there: Movement.validate_charge_destination, off_trajectory).
    -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays on a
    -- traced line, Movement.charge_base_on_traced_line): at (0, 7) the
    -- charger's base is 0.58" from the clear tangent line to o's base, so the
    -- door accepts o again and the ORIGINAL answer is back. (The refused
    -- version of this board, o moved to a true flank, is s129 LG4.)
    s81_charge_pick = "charge t|charge o|charge t|generic|first target|first target (list)[o]",
    s81_deploy = "stage Knight of Astaris|stage Cursehost Boar|stage Boneclaw Raider|done staging|generic"
        .. " // place Cabra Mauler@-13.23,-13.23|place Cabra Mauler@-12.73,-13.94"
        .. "|place Cabra Mauler@-13.94,-12.73|generic",
    s81_menu_charge = "charge rd@0.00,6.49|move@0.00,6.00|move@-3.00,5.20|move@3.00,5.20|end activation|generic",
    s81_menu_kill_first = "attack low|attack big|end activation|generic",
    s81_menu_move = "move@-5.76,-5.76|move@-8.45,-4.20|move@-4.20,-8.45|end activation|generic",
    s81_move_goal = "enemy:e;husk:h",
    s81_unit_order = "near,mid,far",
    s82_echo_reserve = "2",
    s82_menu_skill = "skill Wild Strike a|attack a|attack b|end activation|generic",
    s82_menu_spell = "cast Unmake|attack a|end activation|generic",
    s82_skill_targets = "targets x3[b+a+a]|generic",
    s82_spell_targets = "target boar|target knight|target tank|generic",
    s85_granted = "granted attack a|granted attack b|generic // granted attack a|granted attack b|generic",
    -- The COARSE lattice (the S89 fine pass switched off inside the scenario;
    -- it is appended after these, fenced in the F3 examples).
    s85_terrain = "n=286;6,0,0;6,0,90;6,-2,0;6,2,0;6,-2,90;6,2,90;4,-6,0;4,6,0;6,-4,0;6,4,0;4,-6,90;4,6,90",
}

describe("S89 Normal identity (golden) and the level canary", function()
    local G = dofile("spec/helpers/s89_golden.lua")

    -- S105 amendment: by the owner's direction S105 changes NORMAL as well
    -- as Hard (refused lone charges, scored moves, engaged units leaving, the
    -- S105 fan) -- and those reads are the Hard value model's (Bot.kill_value,
    -- the attack profile), so "Normal never calls the evaluator" no longer
    -- holds with them on. The golden keeps pinning the ORIGINAL Normal with
    -- the five S105 keys off; S105's Normal answers are pinned in
    -- spec/s105_dont_go_alone_spec.lua (M, B).
    -- S106 amendment: the same for the five S106 keys (roles in play: posts,
    -- role charges, support first, target value, self-harm); S106's Normal
    -- answers are pinned in spec/s106_roles_in_play_spec.lua.
    local S105_KEYS = {
        lone_charge = true,
        move_score = true,
        leave = true,
        move_fan = true,
        no_dither = true,
        post = true,
        role_charge = true,
        support_first = true,
        target_value = true,
        self_harm = true,
        -- S107 (amended): the step-4 keys reach Normal's menu and order.
        deny = true,
        claim_tempo = true,
        king_play = true,
        round_plan = true,
        bid_stake = true,
        cast_commit = true,
        race = true,
        next_risk = true,
        -- S109 (amended): the step-5 keys reach Normal's deploy and menu.
        deploy_plan = true,
        buy_plan = true,
        plan_gaps = true,
        group_advance = true,
        -- S111 (amended): the step-6 keys reach Normal's menu (the fight
        -- plan, a likely kill before a walk), order and target rank (Death
        -- Throes); S111's Normal answers are pinned in s111_group_attack_spec.
        group_attack = true,
        follow_front = true,
        bid_focus = true,
        claim_fix = true,
        score_guard = true,
        opp_answers = true,
        hand_plan = true,
    }
    before_each(function()
        Bot.TUNE_OFF = { player1 = S105_KEYS, player2 = S105_KEYS }
    end)
    after_each(function()
        Bot.TUNE_OFF = {}
    end)

    local function poison()
        local function boom()
            error("the Hard evaluator was called at Normal")
        end
        stub(Combat, "preview_attack", boom)
        stub(Bot, "attack_profile", boom)
        stub(Bot, "attack_score", boom)
        stub(Bot, "kill_value", boom)
        stub(Bot, "sweep_score", boom)
        stub(Bot, "attacks_p_kill", boom)
        stub(Bot, "two_attack_p_kill", boom)
    end

    it("every Normal answer equals the ORIGINAL code's (the fixes accounted for)", function()
        local got = G.run_all()
        for name, want in pairs(GOLDEN) do
            assert.are.equal(want, got[name], name)
        end
        for name in pairs(got) do
            assert.is_not_nil(GOLDEN[name], "a scenario with no golden: " .. name)
        end
    end)

    it("and the same with the Hard evaluator stubbed to error()", function()
        poison()
        local got = G.run_all()
        for name, want in pairs(GOLDEN) do
            assert.are.equal(want, got[name], name)
        end
        for _, l in ipairs(said) do
            assert.is_nil(l:find("policy fault", 1, true), l)
        end
    end)

    it("an explicit Normal seat answers the golden too", function()
        Bot._levels.player2 = "normal" -- a driver writing the store directly
        local got = G.run_all()
        Bot._levels.player2 = nil
        for name, want in pairs(GOLDEN) do
            assert.are.equal(want, got[name], name)
        end
        assert.is_nil(Bot._level_hits.player2, "Normal never bumps the canary")
    end)

    -- S102 fix round (finding 3): the golden boards never hold the S102
    -- cards; a Normal seat holding them still never bumps the canary.
    it("Normal never bumps the canary with Deadly Bargain / Trial of Stone in hand (the shared plans)", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("ally", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, "Uncaged Experiment", 2)
        card_unit("pen", "player2", { -8, 1, 8 }, "Revalis Penitent", 1)
        State.players.player2.hand = { "Trial of Stone", "Deadly Bargain", "Tragedy of Greed" }
        State.players.player2.deck = { BOAR, BOAR, BOAR }
        State.players.player2.echo = 20
        activate("me")
        local names = {}
        for _, s in ipairs(Bot.castable_spells("player2", "me")) do
            names[s.card_name] = s.seeker_plan ~= nil
        end
        assert.is_true(names["Trial of Stone"], "fixture: the Trial plan fires")
        assert.is_true(names["Deadly Bargain"], "fixture: the Bargain plan fires")
        Bot.decision_answers(menu("me"))
        assert.is_nil(Bot._level_hits.player2, "Normal never bumps the canary")
    end)

    it("Normal never bumps the canary in an Echo of Sarstan window (the shared reaction)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.6, 1, 0 }, "Disgraced Kinship", 3)
        card_unit("B", "player2", { 8, 1, 8 }, BOAR)
        State.players.player2.hand = { "Echo of Sarstan" }
        State.players.player2.deck = { "Somber Surrender", BOAR, BOAR, BOAR }
        State.initiative = "player1"
        State.active_player = "player1"
        activate("A")
        stub(Spells, "can_play_spell", function()
            return { valid = true }
        end)
        local a = Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "damage_about_to_be_dealt",
                trigger_context = { source = "attack", source_unit_id = "A", target_id = "D", amount = 4 },
                available_swifts = { "Echo of Sarstan" },
            },
        })
        assert.are.equal("Echo of Sarstan", a[1] and a[1].value.card_name, "fixture: Normal plays it")
        assert.is_nil(Bot._level_hits.player2, "Normal never bumps the canary")
    end)

    it("the canary: every Hard branch bumps its own tag, Normal none", function()
        local G2 = G -- the golden boards, played at Hard
        Bot.set_level("player2", "hard")
        G2.run_all()
        -- Cleave and granted AP are not among the golden boards: ask them.
        win_kill_board()
        Bot.decision_answers({
            type = "cleave_attack",
            player_key = "player2",
            context = { unit_id = "me", targets = { "mauler", "knight" } },
        })
        Bot.decision_answers({
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = { unit_id = "me", ap_budget = 1, targets = { { unit_id = "knight", attack_type = "melee" } } },
        })
        State.players.player2.hand = { "Unmake", "Twin Flames" }
        husk("hb", { -10, 1, -10 })
        husk("hb2", { -12, 1, -6 })
        Bot.decision_answers({ type = "setup_bid", player_key = "player2", context = {} })
        Bot._skill_plan = nil
        Bot.decision_answers({
            type = "action_select_skill_target",
            player_key = "player2",
            context = { unit_id = "me", skill_name = "Wild Strike", valid_targets = { "knight" }, mandatory = true },
        })
        local t = Bot._level_hits.player2
        assert.is_table(t)
        for _, tag in ipairs({
            "action_menu",
            "unit_order",
            "move_goal",
            "echo_reserve",
            "cleave",
            "spell_target",
            "deploy_place",
            "granted_ap",
            "skill_target",
            "deploy",
            "granted_attack",
            "bid",
        }) do
            assert.is_true((t[tag] or 0) > 0, "Hard bumped " .. tag)
        end
        assert.is_nil(Bot._level_hits.player1, "the Normal seat stays clean")
        assert.is_nil(State._level_hits, "never in State")
    end)

    it("the profile cap degrades without error (scored first, then Normal's order)", function()
        win_kill_board()
        Bot.set_level("player2", "hard")
        local cap = Bot.HARD_PROFILE_CAP
        Bot.HARD_PROFILE_CAP = 0
        finally(function()
            Bot.HARD_PROFILE_CAP = cap
        end)
        local h = menu_labels("me")
        Bot.set_level("player2", "normal")
        assert.are.same(menu_labels("me"), h)
    end)
end)

describe("S89 defect fixes (every level)", function()
    it("Reload: after one ranged attack the bot offers no second (the engine would refuse it)", function()
        card_unit("me", "player2", { 0, 1, 0 }, CROSSBOW)
        card_unit("foe", "player1", { 0, 1, 5 }, MAULER)
        activate("me")
        local function ranged()
            for _, a in ipairs(Bot.legal_actions("me", { moves = false })) do
                if a.kind == "attack" and a.attack_type == "ranged" then
                    return true
                end
            end
            return false
        end
        assert.is_true(ranged(), "fixture: the first shot is offered")
        -- What Actions.perform_attack writes after a ranged attack.
        State.current_activation.ranged_attacks = 1
        assert.is_false(ranged())
        local refused = nil
        Actions.perform_attack("me", "foe", "ranged", function(r)
            refused = r
        end)
        assert.are.equal("Reload: only one ranged attack per activation", refused and refused.reason)
    end)

    it("Reload: a unit without the skill keeps its second shot", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Deadeye Archer")
        card_unit("foe", "player1", { 0, 1, 5 }, MAULER)
        activate("me")
        State.current_activation.ranged_attacks = 1
        local n = 0
        for _, a in ipairs(Bot.legal_actions("me", { moves = false })) do
            if a.kind == "attack" and a.attack_type == "ranged" then
                n = n + 1
            end
        end
        assert.are.equal(1, n)
    end)

    it("charge: a landing the charge door refuses is not offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 0, 1, 9 }, MAULER)
        activate("me")
        local function charges()
            local n = 0
            for _, a in ipairs(Bot.legal_actions("me", { moves = false })) do
                if a.kind == "charge" then
                    n = n + 1
                end
            end
            return n
        end
        assert.are.equal(1, charges(), "fixture: the real door accepts this charge")
        stub(Phases, "_charge_landing", function()
            return { valid = false, reason = "could not draw straight line (blocked by x)" }
        end)
        assert.are.equal(0, charges())
    end)

    it("charge pick: the fallback candidates are those the door accepts at that landing", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("t", "player1", { 0, 1, 9 }, MAULER)
        card_unit("b", "player1", { 1.5, 1, 9 }, MAULER)
        Bot._charge_plan = { unit_id = "me", target_id = "t" }
        stub(Phases, "_charge_landing", function(_, tid)
            return { valid = tid == "t" }
        end)
        local d = {
            type = "action_charge_pick_target",
            player_key = "player2",
            context = { unit_id = "me", destination = { 0, 1, 7 }, candidates = { "b", "t" } },
        }
        local l = labels(Bot.decision_answers(d))
        assert.are.equal("charge t", l[1], "the planned target first")
        assert.is_nil(index_of(l, "charge b"))
    end)

    it("terrain: the fine lattice is searched after the coarse one, and finds its gaps", function()
        local fp = Geometry.obb_footprint({ x = 0, y = 1, z = 0 }, { x = 2, y = 1, z = 2 }, 0)
        stub(Bot, "piece_footprint", function()
            return fp
        end)
        State.terrain_pieces = {}
        -- Legal only within 0.35" of an odd x (the point AND its 0.3"
        -- jitters): between every two coarse (2") rows.
        stub(Placement, "validate_terrain_placement", function(f)
            local x = f.origin[1]
            return math.abs(x % 2 - 1) <= 0.35
        end)
        local st = Bot.terrain_search_new("P", 3)
        local coarse = 0
        for i, c in ipairs(st.cands) do
            local on = (c.x % 2 == 0) and (c.z % 2 == 0)
            if on then
                coarse = coarse + 1
                assert.are.equal(i, coarse, "every coarse candidate precedes every fine one")
            end
        end
        Bot.terrain_search_step(st, math.huge)
        assert.are.equal(3, #st.out)
        for _, p in ipairs(st.out) do
            assert.are.equal(1, math.abs(p.x % 2))
        end
        local fine = Bot.TERRAIN_FINE_STEP
        Bot.TERRAIN_FINE_STEP = nil
        finally(function()
            Bot.TERRAIN_FINE_STEP = fine
        end)
        assert.are.equal(0, #Bot.terrain_points("P", 3), "the coarse lattice alone finds nothing")
    end)
end)

-- =========================================================================
describe("S89 D7 -- Hard staging keeps a damage spell affordable", function()
    it("3 units down, Unmake (5) in hand, 8 echo: Hard drops the 6-echo Raider, Normal stages it", function()
        card_unit("a", "player2", { 0, 1, 0 }, MAULER)
        card_unit("b", "player2", { 2, 1, 0 }, MAULER)
        card_unit("c", "player2", { 4, 1, 0 }, MAULER)
        State.players.player2.hand = { RAIDER, BOAR, "Unmake" }
        State.players.player2.echo = 8
        State.deploy_state = { staged = { player2 = {} } }
        assert.is_nil(Bot.spell_exclusion("Unmake"), "fixture: a spell the bot casts")
        local d = {
            type = "deploy_select",
            player_key = "player2",
            context = { deployable = { { card_name = BOAR, echo_cost = 2 }, { card_name = RAIDER, echo_cost = 6 } } },
        }
        local n = labels(Bot.decision_answers(d))
        assert.is_not_nil(index_of(n, "stage " .. RAIDER))
        Bot.set_level("player2", "hard")
        local h = labels(Bot.decision_answers(d))
        assert.is_nil(index_of(h, "stage " .. RAIDER), "8 - 6 < 5")
        assert.is_not_nil(index_of(h, "stage " .. BOAR), "8 - 2 >= 5")
        assert.is_not_nil(index_of(h, "done staging"))
    end)
end)

-- =========================================================================
describe("S89 strategy notes (owner addendum) -- deny and the late husk unit", function()
    it("D7b: a reinforcement goes to the husk an enemy claimant holds, over a nearer empty one", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 0, 1, 10 }, RAIDER)
        -- Husks far enough out that the 2.05in ring point clears them (B1).
        card_unit("claimer", "player1", { 5.9, 1, 10 }, MAULER) -- not Clumsy: it can claim
        husk("h_empty", { 4.2, 1, 0 })
        husk("h_taken", { 4.7, 1, 10 })
        State.round = 2
        State.deploy_state =
            { staged = { player2 = { { card_name = MAULER, echo_paid = 4, drop_position = { 0, 1, 0 } } } } }
        Bot.set_level("player2", "hard")
        local d = { type = "deploy_place", player_key = "player2", context = {} }
        local deny = Bot.HARD.DEPLOY_DENY_INCHES
        finally(function()
            Bot.HARD.DEPLOY_DENY_INCHES = deny
        end)
        Bot.HARD.DEPLOY_DENY_INCHES = 0
        local p0 = Bot.decision_answers(d)[1].value.position
        assert.is_true(math.abs(p0[3]) < 1, "without the deny pull: the nearer empty husk")
        Bot.HARD.DEPLOY_DENY_INCHES = deny
        local p1 = Bot.decision_answers(d)[1].value.position
        assert.is_true(math.abs(p1[3] - 10) < 1, "with it: the claimant's husk")
    end)

    it("D3: a unit that can still reach a husk this round activates LAST", function()
        card_unit("near", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("far", "player2", { -10, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 14, 1, 14 }, MAULER)
        husk("h", { 6, 1, 0 })
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        assert.are.equal(
            "near",
            pre_s107("player2", function()
                return Bot.unit_order("player2")
            end)[1],
            "fixture: Normal starts with the nearest"
        )
        Bot.set_level("player2", "hard")
        local h = Bot.unit_order("player2")
        assert.are.equal("near", h[#h])
    end)
end)

describe("S89 D7b -- the ring point aimed at the husk", function()
    it("the reinforcement lands on the anchor-to-husk line, not on the nearest of 8 compass points", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        card_unit("anchor", "player2", { 0, 1, 0 }, RAIDER)
        husk("h", { 6, 1, 2.8 }) -- about 25 degrees: between two compass points
        State.round = 2
        State.deploy_state =
            { staged = { player2 = { { card_name = MAULER, echo_paid = 4, drop_position = { 0, 1, 0 } } } } }
        Bot.set_level("player2", "hard")
        local d = { type = "deploy_place", player_key = "player2", context = {} }
        local p = Bot.decision_answers(d)[1].value.position
        -- On the line: z / x equals the husk's 1.4 / 3.
        assert.is_true(math.abs(p[3] * 6 - p[1] * 2.8) < 1e-6, "aimed: " .. p[1] .. "," .. p[3])
        Bot.HARD.ANCHOR_AIM = false
        finally(function()
            Bot.HARD.ANCHOR_AIM = true
        end)
        local q = Bot.decision_answers(d)[1].value.position
        assert.is_false(math.abs(q[3] * 6 - q[1] * 2.8) < 1e-6, "without the aim: a compass point")
    end)
end)

describe("S89 D7b -- spread: a husk an own unit holds does not pull the reinforcement", function()
    it("the reinforcement goes to the open husk, not beside the holder", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        card_unit("holder", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 0, 1, 10 }, RAIDER)
        husk("h_held", { 2.0, 1, 0 })
        husk("h_open", { 6, 1, 10 })
        State.round = 2
        State.deploy_state =
            { staged = { player2 = { { card_name = MAULER, echo_paid = 4, drop_position = { 0, 1, 0 } } } } }
        Bot.set_level("player2", "hard")
        local d = { type = "deploy_place", player_key = "player2", context = {} }
        local p = Bot.decision_answers(d)[1].value.position
        assert.is_true(math.abs(p[3] - 10) < 1, "at the open husk")
        Bot.HARD.DEPLOY_SPREAD = false
        finally(function()
            Bot.HARD.DEPLOY_SPREAD = true
        end)
        local q = Bot.decision_answers(d)[1].value.position
        assert.is_true(math.abs(q[3]) < 2.2, "without spread: beside the held one " .. q[1] .. "," .. q[3])
    end)
end)

describe("S89 D4 -- deny: an enemy claimant outranks a nearer enemy", function()
    it("a unit with no husk to go to goes for the claimer (engaging it denies the claim)", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("near", "player1", { 4, 1, 0 }, MAULER)
        card_unit("claimer", "player1", { -9, 1, 0 }, MAULER)
        husk("h", { -10.6, 1, 0 })
        assert.are.equal("near", Bot.move_goal("me").id, "Normal: the nearest enemy")
        Bot.set_level("player2", "hard")
        -- No husk assignment for `me` (else it walks to the husk itself).
        local eta = Bot.HARD.HUSK_MAX_ETA
        Bot.HARD.HUSK_MAX_ETA = -1
        finally(function()
            Bot.HARD.HUSK_MAX_ETA = eta
        end)
        assert.are.equal("claimer", Bot.move_goal("me").id)
    end)
end)

-- =========================================================================
-- Fix round 1, B1 (ruling M4-ctl-4): Bridge.validate_placement checks units
-- only, so a Hard deploy point is ALSO judged against husks
-- (Bridge.worst_overlap) and tall / short terrain (the base test
-- validate_move uses), with the CLAIMED standee's real radius at delivery.
describe("S89 fix B1 -- a Hard deploy point never lands on a husk or in terrain", function()
    local placed
    local function setup()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        card_unit("anchor", "player2", { 0, 1, 0 }, RAIDER)
        State.round = 2
        State.deploy_state = {
            staged = {
                player2 = { { card_name = MAULER, echo_paid = 4, card_guid = nil, drop_position = { 0, 1, 0 } } },
            },
        }
        Bot.set_level("player2", "hard")
        placed = nil
        stub(Bot, "_resolve", function(v)
            placed = v
        end)
    end

    ---A claimed standee of radius `r` (inches), through the engine's own
    ---claim door shape: callback(ok, guid).
    local function claim_with(r)
        local obj = {
            getGUID = function()
                return "std"
            end,
            getBoundsNormalized = function()
                local s = Movement.to_tts(2 * r)
                return { size = { x = s, y = 1, z = s } }
            end,
            setPosition = function() end,
        }
        stub(_G, "getObjectFromGUID", function(g)
            return (g == "std") and obj or nil
        end)
        Bridge._base_radius_cache.std = nil
        stub(Bridge, "claim_standee_for_card", function(_, _, _, cb)
            cb(true, "std")
        end)
        stub(Bridge, "return_standee_to_origin", function() end)
    end

    local function overlaps(p, r)
        local w = Bridge.worst_overlap(p, r, "std")
        local t = Terrain.circle_overlaps_region(p, r, { tall = true, short = true })
        return w ~= nil or t == true
    end

    it("the reviewer's geometry: anchor rim 0.85in from the husk rim", function()
        setup()
        -- Raider (headless 0.75in base), husk base 0.75in (Bridge's fallback
        -- for a guid it cannot read): centres 0.75 + 0.85 + 0.75 apart.
        husk("h", { Movement.to_tts(2.35), 1, 0 })
        local d = { type = "deploy_place", player_key = "player2", context = {} }
        local list = Bot.decision_answers(d)
        assert.is_true(#list > 0)
        local p = list[1].value.position
        assert.is_false(overlaps(p, 0.75), "the offered point is clear of the husk")
        claim_with(1.25)
        State.pending_decision = d
        list[1].deliver(d)
        assert.is_table(placed, "a point was sent")
        assert.is_false(overlaps(placed.position, 1.25), "re-judged with the claimed standee's real radius")
        assert.is_true(
            Movement.rim_distance_position("anchor", placed.position, 1.25) <= Config.REINFORCEMENT_RANGE + 0.001,
            "still a legal reinforcement beside the anchor"
        )
    end)

    it("S98 fix round (drift 2): the Hard point redirects a claim flight in the air, else sets", function()
        for _, flying in ipairs({ true, false }) do
            setup()
            husk("h", { Movement.to_tts(2.35), 1, 0 })
            local d = { type = "deploy_place", player_key = "player2", context = {} }
            local list = Bot.decision_answers(d)
            claim_with(1.25)
            local obj = getObjectFromGUID("std")
            local sets = 0
            obj.setPosition = function()
                sets = sets + 1
            end
            local redirected = {}
            stub(Bridge, "retarget_claimed_standee", function(g, p)
                table.insert(redirected, { g, p[1], p[3] })
                return flying
            end)
            State.pending_decision = d
            list[1].deliver(d)
            assert.is_table(placed)
            assert.are.same({ { "std", placed.position[1], placed.position[3] } }, redirected)
            assert.are.equal(flying and 0 or 1, sets, "flying=" .. tostring(flying))
        end
    end)

    it("the delivery re-judges with the claimed standee's radius, not the query's assumption", function()
        setup()
        -- 4in out: the aimed ring point clears the husk for the assumed
        -- 1.0in base (2.05in from the anchor, 1.95in from the husk centre)
        -- but not for the real 1.25in one (needs 2.0in).
        husk("h", { Movement.to_tts(4.0), 1, 0 })
        local d = { type = "deploy_place", player_key = "player2", context = {} }
        local list = Bot.decision_answers(d)
        claim_with(1.25)
        State.pending_decision = d
        list[1].deliver(d)
        assert.is_table(placed)
        assert.is_false(overlaps(placed.position, 1.25))
    end)

    it("a tall terrain region beside the anchor is never a deploy point", function()
        setup()
        husk("h", { Movement.to_tts(6), 1, 0 })
        -- A wall across the husk side of the anchor ring.
        local poly = { { 1.6, -3 }, { 2.6, -3 }, { 2.6, 3 }, { 1.6, 3 } }
        Terrain.register_terrain({
            guid = "wall_b1",
            card_name = "Wall",
            position = { 2.1, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 2.1, 0 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        local d = { type = "deploy_place", player_key = "player2", context = {} }
        local list = Bot.decision_answers(d)
        assert.is_true(#list > 0)
        assert.is_false(overlaps(list[1].value.position, 0.75))
        claim_with(1.2)
        State.pending_decision = d
        list[1].deliver(d)
        assert.is_table(placed)
        assert.is_false(overlaps(placed.position, 1.2))
    end)
end)

-- =========================================================================
-- Fix round 1, M2: one example per TERM a wrong value could change, each with
-- an input that reaches only that term (H = Bot._H, the spec hook).
-- =========================================================================
local H = Bot._H

---A claimant: an enemy (player1) Mauler standing in claim range of husk
---"hc", nobody else near it.
local function claimant_board()
    card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("cl", "player1", { 10, 1, 0 }, MAULER)
    husk("hc", { 11.4, 1, 0 })
    Engagement.update()
end

describe("S89 M2 -- H.value", function()
    it("H1: a claimant's kill is worth exactly CLAIM_DENY_VALUE more", function()
        claimant_board()
        assert.are.equal("hc", H.claimant("cl"), "fixture: the engine's claim predicate passes")
        local with = H.value("me", "cl", 1, 12)
        State.husks.hc = nil
        local without = H.value("me", "cl", 1, 12)
        assert.are.equal(Bot.HARD.CLAIM_DENY_VALUE, with - without)
    end)

    it("H2: the chip term is the share of the target's CURRENT health dealt", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("t", "player1", { 1.6, 1, 0 }, MAULER, 6) -- 6 of 12
        local v = Bot.kill_value("t", nil, "me")
        assert.is_true(math.abs(H.value("me", "t", 0, 3) - Bot.CHIP_WEIGHT * v * 3 / 6) < 1e-9)
    end)
end)

describe("S89 M2 -- counts and skill follow-ups", function()
    it("H3: a Reload unit's unspent shot is ONE ranged attack, whatever the AP", function()
        card_unit("me", "player2", { 0, 1, 0 }, CROSSBOW)
        card_unit("foe", "player1", { 0, 1, 5 }, MAULER)
        activate("me")
        assert.are.equal(1, H.plain_count("me", "ranged", 2))
        assert.are.equal(2, H.plain_count("me", "melee", 2))
    end)

    it("H4: a 1-AP skill at 2 AP is the skill plus (1 - p_kill) x the plain follow-up", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("t", "player1", { 1.6, 1, 0 }, RAIDER, 6)
        activate("me")
        local s, pk = H.score("me", "t", "melee", "Wild Strike")
        local f = H.plain("me", "t", "melee", 1)
        assert.is_true(pk > 0 and pk < 1, "fixture: an uncertain kill")
        assert.is_true(math.abs(H.skill_value("me", "Wild Strike", "t", 2) - (s + (1 - pk) * f)) < 1e-9)
        -- With 1 AP there is no follow-up.
        assert.is_true(math.abs(H.skill_value("me", "Wild Strike", "t", 1) - s) < 1e-9)
    end)

    it("H4b: a 2-AP skill is weighed against TWO plain attacks (Onslaught's 3 swings beat 2)", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Disgraced Kinship")
        card_unit("t", "player1", { 1.6, 1, 0 }, RAIDER, 7)
        activate("me")
        local skill = H.skill_value("me", "Onslaught", "t", 2)
        local two = H.plain("me", "t", "melee", H.plain_count("me", "melee", 2))
        assert.is_true(skill > two, "three swings outscore two")
        Bot.set_level("player2", "hard")
        assert.are.equal("skill Onslaught t", menu_labels("me")[1])
    end)

    it("H24: the menu re-aims an attack skill at its best Hard target", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("mauler", "player1", { 1.6, 1, 0 }, MAULER, 6)
        card_unit("knight", "player1", { -1.6, 1, 0 }, KNIGHT, 7)
        State.players.player2.mastery = 35
        activate("me")
        assert.is_not_nil(index_of(menu_labels("me"), "skill Wild Strike mauler"), "Normal: the lowest HP")
        Bot.set_level("player2", "hard")
        local h = menu_labels("me")
        assert.is_not_nil(index_of(h, "skill Wild Strike knight"), "Hard: the winning kill")
        assert.is_nil(index_of(h, "skill Wild Strike mauler"))
    end)
end)

describe("S89 M2 -- the menu's charges, spells, holder and Frenzied", function()
    it("H5: a charge on a claimant outranks a charge on a weaker non-claimant", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("low", "player1", { 0, 1, 8 }, BOAR, 4) -- Clumsy: never a claimant
        card_unit("cl", "player1", { 8, 1, 0 }, MAULER)
        husk("hc", { 9.4, 1, 0 })
        activate("me")
        assert.are.equal("hc", H.claimant("cl"))
        local n = pre_s107("player2", function()
            return menu_labels("me")
        end)
        assert.is_true(index_of(n, "charge low") < index_of(n, "charge cl"), "Normal: lowest HP first")
        -- S107: Normal now denies too (key "deny").
        local n2 = menu_labels("me")
        assert.is_true(index_of(n2, "charge cl") < index_of(n2, "charge low"), "Normal (S107): the claimant first")
        Bot.set_level("player2", "hard")
        local h = menu_labels("me")
        assert.is_true(index_of(h, "charge cl") < index_of(h, "charge low"), "Hard: engaging the claimant denies 10")
    end)

    it("H6: a damage spell whose only kill is the unit's own near-certain kill is dropped", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("weak", "player1", { 1.6, 1, 0 }, MAULER, 1)
        State.players.player2.hand = { "Unmake" }
        State.players.player2.echo = 10
        activate("me")
        assert.is_not_nil(index_of(menu_labels("me"), "cast Unmake"), "fixture: Normal casts it")
        Bot.set_level("player2", "hard")
        assert.is_nil(index_of(menu_labels("me"), "cast Unmake"))
        -- A second kill the unit cannot make keeps the spell.
        card_unit("far", "player1", { 0, 1, 9 }, MAULER, 5)
        assert.is_not_nil(index_of(menu_labels("me"), "cast Unmake"))
    end)

    it("H7: a unit that cannot claim holds a husk while an enemy that could claim is near", function()
        card_unit("me", "player2", { 0, 1, 0 }, BOAR) -- Clumsy
        husk("h", { 1.6, 1, 0 })
        card_unit("foe", "player1", { 9, 1, 0 }, MAULER)
        assert.is_true(H.holding("me"))
        State.units.foe.position = { 0, 1, 14 } -- now beyond CONTEST_RADIUS of the husk
        assert.is_false(H.holding("me"))
    end)

    it("H22: an engaged unit holds nothing", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        husk("h", { -1.6, 1, 0 })
        assert.is_true(H.holding("me"), "fixture: it holds while free")
        card_unit("foe", "player1", { 1.6, 1, 0 }, MAULER)
        Engagement.update()
        assert.is_false(H.holding("me"))
        assert.is_nil(H.held_husk("me"))
    end)

    it("H23: a Frenzied unit keeps its compelled charge, even holding a husk", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Paxos Gorehorn")
        husk("h", { -1.6, 1, -0.6 })
        card_unit("foe", "player1", { 0, 1, 9 }, MAULER)
        activate("me")
        assert.is_true(Bot.frenzied("me"), "fixture: the charge is compelled")
        Bot.set_level("player2", "hard")
        assert.is_true(H.holding("me"), "fixture: and it holds a husk")
        assert.are.equal("charge foe", menu_labels("me")[1])
    end)
end)

describe("S89 M2 -- activation order and the move goal", function()
    it("H8: a winning charge outranks a small attack (CHARGE_ORDER_WEIGHT is a positive weight)", function()
        card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("boar", "player1", { 1.6, 1, 0 }, BOAR)
        card_unit("b", "player2", { 0, 1, 14 }, RAIDER)
        card_unit("knight", "player1", { 0, 1, 22 }, KNIGHT, 3)
        State.players.player2.mastery = 35
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        assert.is_true(Movement.validate_charge("b", "knight").valid, "fixture: b can charge the knight")
        assert.are.equal(
            "a",
            pre_s107("player2", function()
                return Bot.unit_order("player2")
            end)[1],
            "Normal: the unit that can attack"
        )
        Bot.set_level("player2", "hard")
        Bot.HARD.OFF.goal = true
        finally(function()
            Bot.HARD.OFF.goal = nil
        end)
        assert.are.equal("b", Bot.unit_order("player2")[1])
    end)

    it("H9: the husk goes to the unit that can CLAIM it before a nearer one that cannot", function()
        card_unit("boar", "player2", { 0, 1, 0 }, BOAR) -- Clumsy
        card_unit("raider", "player2", { 0, 1, 3 }, RAIDER)
        husk("h", { 6, 1, 0 })
        Bot.set_level("player2", "hard")
        local a = H.assignment("player2")
        assert.are.equal("h", a.raider)
        assert.is_nil(a.boar)
    end)

    it("H19: an enemy goal is discounted by (1 + activations to reach it)", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("near", "player1", { 2.2, 1, 0 }, BOAR) -- already in reach: 0 activations
        card_unit("far", "player1", { -26, 1, 0 }, KNIGHT)
        Bot.set_level("player2", "hard")
        assert.are.equal("near", Bot.move_goal("me").id)
    end)
end)

describe("S89 M2 -- staging", function()
    local function stage_board(echo)
        card_unit("a", "player2", { 0, 1, 0 }, MAULER)
        card_unit("b", "player2", { 2, 1, 0 }, MAULER)
        card_unit("c", "player2", { 4, 1, 0 }, MAULER)
        State.players.player2.hand = { RAIDER, "Unmake" }
        State.players.player2.echo = echo
        State.deploy_state = { staged = { player2 = {} } }
        Bot.set_level("player2", "hard")
        return {
            type = "deploy_select",
            player_key = "player2",
            context = { deployable = { { card_name = RAIDER, echo_cost = 6 } } },
        }
    end

    it("H11: echo left EXACTLY the spell's cost keeps the unit (the test is <)", function()
        local d = stage_board(11) -- 11 - 6 = 5 = Unmake
        assert.is_not_nil(index_of(labels(Bot.decision_answers(d)), "stage " .. RAIDER))
        State.players.player2.echo = 10
        assert.is_nil(index_of(labels(Bot.decision_answers(d)), "stage " .. RAIDER))
    end)

    it("H12: the seeker is staged whatever it costs", function()
        local d = stage_board(8)
        State.players.player2.seeker_card = RAIDER
        assert.is_not_nil(index_of(labels(Bot.decision_answers(d)), "stage " .. RAIDER))
    end)
end)

describe("S89 M2 -- targets", function()
    local function spell_prompt(ids)
        return {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Unmake", valid_targets = ids, max_targets = 1 },
        }
    end

    it("H13: a kill the active unit makes itself ranks after another kill", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("mine", "player1", { 1.6, 1, 0 }, KNIGHT, 1) -- the unit's own kill
        card_unit("other", "player1", { 0, 1, 8 }, BOAR, 5)
        activate("me")
        menu_labels("me")
        Bot.set_level("player2", "hard")
        Bot._cast_plan = { pk = "player2", card_name = "Unmake", harmful = true }
        assert.are.equal("target other", labels(Bot.decision_answers(spell_prompt({ "mine", "other" })))[1])
    end)

    it("H20: the spell's chip counts its damage against the target's health", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("big", "player1", { 0, 1, 8 }, "Herald of Salvation") -- 18 HP, echo 8
        card_unit("mid", "player1", { 8, 1, 0 }, RAIDER) -- 12 HP, echo 6
        activate("me")
        menu_labels("me")
        Bot.set_level("player2", "hard")
        Bot._cast_plan = { pk = "player2", card_name = "Unmake", harmful = true }
        -- 10 of 12 HP beats 10 of 18 HP despite the lower kill value.
        assert.are.equal("target mid", labels(Bot.decision_answers(spell_prompt({ "big", "mid" })))[1])
    end)

    local function onslaught_prompt()
        return {
            type = "action_select_skill_target",
            player_key = "player2",
            context = {
                unit_id = "me",
                skill_name = "Onslaught",
                valid_targets = { { unit_id = "a" }, { unit_id = "b" } },
                max_targets = 3,
                min_targets = 1,
                distinct = false,
            },
        }
    end

    it("H14: Onslaught moves to the next target once the swings so far kill the first", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Disgraced Kinship")
        card_unit("a", "player1", { 1.6, 1, 0 }, RAIDER, 1)
        card_unit("b", "player1", { -1.6, 1, 0 }, RAIDER, 12)
        activate("me")
        menu_labels("me")
        Bot.set_level("player2", "hard")
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Onslaught" }
        assert.are.same({ targets = { "a", "b", "b" } }, Bot.choose(onslaught_prompt()))
        State.units.a.health = 12
        State.units.b.health = 11
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Onslaught" }
        local picks = Bot.choose(onslaught_prompt()).targets
        assert.are.equal(picks[1], picks[2], "no early switch while the first lives")
        assert.are.equal(picks[1], picks[3])
    end)

    it("H15: the planned skill target (the Hard menu's pick) comes first", function()
        card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("a", "player1", { 1.9, 1, 0 }, BEHEMOTH, 6)
        card_unit("b", "player1", { -1.6, 1, 0 }, RAIDER, 6)
        activate("me")
        menu_labels("me")
        Bot.set_level("player2", "hard")
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Wild Strike", target_id = "a" }
        local d = {
            type = "action_select_skill_target",
            player_key = "player2",
            context = { unit_id = "me", skill_name = "Wild Strike", valid_targets = { "a", "b" }, max_targets = 1 },
        }
        assert.are.equal("target a", labels(Bot.decision_answers(d))[1], "the plan wins over b's higher score")
    end)

    it("H16: a granted AP action ranks its attacks by Hard score, best first", function()
        win_kill_board()
        Bot.set_level("player2", "hard")
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = {
                unit_id = "me",
                ap_budget = 1,
                targets = {
                    { unit_id = "mauler", attack_type = "melee" },
                    { unit_id = "knight", attack_type = "melee" },
                },
            },
        }
        assert.are.equal("granted attack knight", labels(Bot.decision_answers(d))[1])
    end)
end)

describe("S89 M2 -- the run, the cache and the depth", function()
    it("H18: a nested Hard entry keeps the outer run's profile budget", function()
        win_kill_board()
        local n = H.run("player2", "spec", function()
            Bot.attack_profile("me", "knight", "melee")
            H.run("player2", "spec_inner", function()
                return {}
            end)
            return Bot._last_eval.profiles
        end)
        assert.are.equal(1, n)
    end)

    it("m6: Bot.tick and Bot.after_load reset a leaked depth", function()
        H.depth = 3
        Bot.tick()
        assert.are.equal(0, H.depth)
        H.depth = 2
        Bot.after_load({}, false)
        assert.are.equal(0, H.depth)
    end)

    it("H21: Hard ranks MORE than Normal's three zone points (DEPLOY_POINTS)", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        local c = Config.DEPLOYMENT_CORNERS[4]
        local sx = (c[1] > 0) and -1 or 1
        local sz = (c[3] > 0) and -1 or 1
        -- A husk out past the zone at 80 degrees from the corner: the best
        -- zone point is the 5in / 80 degree fan point, the 13th candidate.
        local a = math.rad(80)
        husk("h", { c[1] + sx * 7.5 * math.cos(a), 1, c[3] + sz * 7.5 * math.sin(a) })
        State.round = 1
        State.deploy_state = {
            staged = { player2 = { { card_name = MAULER, echo_paid = 4, drop_position = { 0, 1, 0 } } } },
        }
        Bot.set_level("player2", "hard")
        local p =
            Bot.decision_answers({ type = "deploy_place", player_key = "player2", context = {} })[1].value.position
        local dx, dz = p[1] - c[1], p[3] - c[3]
        assert.is_true(math.sqrt(dx * dx + dz * dz) > 4.5, "a far fan point, beyond Normal's first three")
    end)
end)

describe("S89 M2 -- the defect fixes' terms", function()
    it("F2c: each fallback candidate is judged by the door on ITSELF", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player1", { 0, 1, 9 }, MAULER)
        card_unit("b", "player1", { 1.5, 1, 9 }, MAULER)
        Bot._charge_plan = nil
        stub(Phases, "_charge_landing", function(_, tid)
            return { valid = tid == "b" }
        end)
        local d = {
            type = "action_charge_pick_target",
            player_key = "player2",
            context = { unit_id = "me", destination = { 0, 1, 7 }, candidates = { "a", "b" } },
        }
        local l = labels(Bot.decision_answers(d))
        assert.are.equal("charge b", l[1])
        assert.is_nil(index_of(l, "charge a"))
    end)

    local function terrain_stub(legal)
        local fp = Geometry.obb_footprint({ x = 0, y = 1, z = 0 }, { x = 2, y = 1, z = 2 }, 0)
        stub(Bot, "piece_footprint", function()
            return fp
        end)
        State.terrain_pieces = {}
        stub(Placement, "validate_terrain_placement", function(f)
            return legal(f.origin[1], f.origin[2])
        end)
    end

    local function near_even(v)
        local m = v % 2
        return math.min(m, 2 - m) <= 0.35
    end

    it("F3d: the fine pass skips only points on BOTH coarse rows (x and z)", function()
        -- Legal only on even x and odd z (with the jitter band).
        terrain_stub(function(x, z)
            return near_even(x) and math.abs(z % 2 - 1) <= 0.35
        end)
        local pts = Bot.terrain_points("P", 3)
        assert.are.equal(3, #pts)
        for _, p in ipairs(pts) do
            assert.are.equal(0, p.x % 2)
            assert.are.equal(1, math.abs(p.z % 2))
        end
    end)

    it("F3: the fine step is 1in -- the gap at (1, 1) is found, a 1.5in lattice would miss it", function()
        terrain_stub(function(x, z)
            return math.abs(x - 1) <= 0.35 and math.abs(z - 1) <= 0.35
        end)
        local pts = Bot.terrain_points("P", 1)
        assert.are.equal(1, #pts)
        assert.are.same({ 1, 1 }, { pts[1].x, pts[1].z })
    end)

    it("F3c: a fine step that is not finer than the coarse one adds nothing", function()
        terrain_stub(function()
            return false
        end)
        local fine = Bot.TERRAIN_FINE_STEP
        finally(function()
            Bot.TERRAIN_FINE_STEP = fine
        end)
        Bot.TERRAIN_FINE_STEP = nil
        local coarse = #Bot.terrain_search_new("P", 3).cands
        Bot.TERRAIN_FINE_STEP = 3
        assert.are.equal(coarse, #Bot.terrain_search_new("P", 3).cands)
    end)

    it("m8: terrain worst case (nothing legal): every candidate checked once, in budgeted slices", function()
        terrain_stub(function()
            return false
        end)
        local st = Bot.terrain_search_new("P", Bot.TERRAIN_KEEP)
        local n = #st.cands
        local slices = 0
        while not Bot.terrain_search_step(st, Bot.TERRAIN_VALIDATION_BUDGET) do
            slices = slices + 1
            assert.is_true(slices < 100, "the search ends")
        end
        assert.are.equal(n, st.calls, "one validator call per candidate (the point fails first)")
        assert.are.equal(1458, n, "coarse 2in + fine 1in lattice x 2 yaws, a 2in piece, bounds-prefiltered")
        assert.are.equal(math.ceil(n / (Bot.TERRAIN_VALIDATION_BUDGET - 4)), st.slices)
    end)
end)

describe("S89 fix round 1 -- the shared husk predicates (m1, m3, m4)", function()
    it("m1: a unit at a husk with an enemy beside the husk is no claimant (the engine's predicate)", function()
        card_unit("cl", "player1", { 10, 1, 0 }, MAULER)
        husk("hc", { 11.4, 1, 0 })
        assert.are.equal("hc", H.claimant("cl"))
        card_unit("me", "player2", { 12.8, 1, 0 }, RAIDER) -- within 1in of the husk
        assert.is_false(Endgame.can_claim_relic("cl", "hc").valid, "fixture: the engine says no")
        assert.is_nil(H.claimant("cl"))
    end)

    it("m3: a relic carrier holds no husk", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        husk("h", { -1.6, 1, 0 })
        assert.are.equal("h", H.held_husk("me"))
        table.insert(State.units.me.attachments, "Boots of Celerity")
        assert.is_nil(H.held_husk("me"))
    end)

    it("m4: a fresh unit gets the husk before an exhausted one as near", function()
        card_unit("tired", "player2", { 0, 1, 1 }, RAIDER) -- the nearer one
        card_unit("fresh", "player2", { 0, 1, 2 }, RAIDER)
        husk("h", { 8, 1, 1 })
        State.units.tired.exhausted = true
        Bot.set_level("player2", "hard")
        local a = H.assignment("player2")
        assert.are.equal("h", a.fresh)
        assert.is_nil(a.tired)
    end)

    it("m4: an engaged unit is never assigned a husk", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, MAULER)
        husk("h", { -6, 1, 0 })
        Engagement.update()
        assert.is_true(Engagement.is_engaged("me"), "fixture: engaged")
        Bot.set_level("player2", "hard")
        assert.is_nil(H.assignment("player2").me)
    end)
end)

describe("S89 fix round 1 -- m10: OFF.goal also covers the late-husk check", function()
    it("with the Hard goal off, the late check reads Normal's goal (the enemy, not the husk)", function()
        card_unit("beh", "player2", { 0, 1, 0 }, "Siro, Hand of Law") -- SPD 4, not Clumsy
        card_unit("other", "player2", { -20, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 0, 1, 10 }, MAULER) -- nearer than the husk, beyond a charge
        husk("h", { 10.1, 1, 0 })
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        assert.are.equal("enemy", Bot.move_goal("beh").kind, "fixture: Normal's goal is the enemy")
        Bot.set_level("player2", "hard")
        assert.are.equal("husk", Bot.move_goal("beh").kind, "fixture: Hard's is the husk")
        local h = Bot.unit_order("player2")
        assert.are.equal("beh", h[#h], "Hard: the husk-reaching unit goes last")
        Bot.HARD.OFF.goal = true
        finally(function()
            Bot.HARD.OFF.goal = nil
        end)
        assert.are.equal("beh", Bot.unit_order("player2")[1], "OFF.goal: Normal's goal, so not late")
    end)
end)

describe("S89 fix round 1 -- the setup bid", function()
    it("Normal bids its cheapest non-unit card; Hard its costliest, to win the corner choice", function()
        State.players.player2.hand = { RAIDER, "Unmake", "Twin Flames" }
        local d = { type = "setup_bid", player_key = "player2", context = {} }
        assert.are.equal("bid Twin Flames", labels(Bot.decision_answers(d))[1])
        Bot.set_level("player2", "hard")
        husk("h", { -10, 1, -10 }) -- a corner worth the card (fix round 2: the bid is conditional)
        husk("h2", { -12, 1, -6 })
        assert.are.equal("bid Unmake", labels(Bot.decision_answers(d))[1])
        assert.is_true((Bot._level_hits.player2.bid or 0) > 0)
    end)
end)

describe("S89 fix round 1 -- strategy note 3: no suicidal shot while engaged", function()
    it("an engaged shooter whose provoked hit would likely kill it does not shoot", function()
        card_unit("me", "player2", { 0, 1, 0 }, CROSSBOW, 2)
        card_unit("adj", "player1", { 1.6, 1, 0 }, MAULER)
        card_unit("far", "player1", { 0, 1, 6 }, MAULER, 3)
        activate("me")
        assert.is_true(Engagement.is_engaged("me"), "fixture: engaged")
        local n = Bot.decision_answers(menu("me"))
        local function ranged(list)
            for _, a in ipairs(list) do
                local v = type(a.value) == "table" and a.value
                if v and v.action == "attack" and v.attack_type == "ranged" then
                    return true
                end
            end
            return false
        end
        assert.is_true(ranged(n), "fixture: Normal shoots")
        Bot.set_level("player2", "hard")
        assert.is_false(ranged(Bot.decision_answers(menu("me"))))
        -- At full health the provoked hit cannot kill: the shot stays.
        State.units.me.health = 8
        assert.is_true(ranged(Bot.decision_answers(menu("me"))))
    end)
end)

-- =========================================================================
-- Fix round 2 (independent verifier): terms its wrong-value mutations left
-- green, each pinned with an input that reaches only that term.
-- =========================================================================
describe("S89 fix round 2 -- pinned terms", function()
    it("B1c: SHORT terrain is no deploy point either", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        card_unit("anchor", "player2", { 0, 1, 0 }, RAIDER)
        husk("h", { Movement.to_tts(6), 1, 0 })
        local poly = { { 1.6, -3 }, { 2.6, -3 }, { 2.6, 3 }, { 1.6, 3 } }
        Terrain.register_terrain({
            guid = "low_b1",
            card_name = "Low wall",
            position = { 2.1, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 2.1, 0 }, 0),
            regions = { { kind = "short", polygon = poly } },
            skills = {},
        })
        State.round = 2
        State.deploy_state = {
            staged = { player2 = { { card_name = MAULER, echo_paid = 4, drop_position = { 0, 1, 0 } } } },
        }
        Bot.set_level("player2", "hard")
        assert.is_false(H.deploy_point_ok("player2", { 2.1, 1.1, 0 }, 1.0, MAULER), "a point on the short wall")
        local p =
            Bot.decision_answers({ type = "deploy_place", player_key = "player2", context = {} })[1].value.position
        assert.is_false(Terrain.circle_overlaps_region(p, 1.0, { short = true }) == true)
    end)

    it("SC9: the husk gap is centre distance - base - husk base - claim range, and feeds eta", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER) -- base 0.75in, SPD 6
        husk("h", { Movement.to_tts(15.15), 1, 0 })
        local hr = Placement.HUSK_BASE_RADIUS
        local gap = H.husk_gap("me", "h")
        assert.is_true(math.abs(gap - (15.15 - 0.75 - hr - Config.HUSK_CLAIM_RANGE)) < 1e-9)
        assert.are.equal(2, H.eta("me", gap), "13.0in at 12in per activation")
        assert.are.equal(1, H.eta("me", 12), "exactly one activation's reach")
    end)

    it("SC5: CHARGE_ORDER_WEIGHT is 0.8 of the charge's own score", function()
        card_unit("b", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("knight", "player1", { 0, 1, 8 }, KNIGHT, 3)
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        Bot.set_level("player2", "hard")
        assert.are.equal(0.8, Bot.HARD.CHARGE_ORDER_WEIGHT)
        local seen = nil
        local real = H.rank
        stub(H, "rank", function(list, score)
            seen = score("b")
            return real(list, score)
        end)
        Bot.HARD.OFF.goal = true
        finally(function()
            Bot.HARD.OFF.goal = nil
        end)
        Bot.unit_order("player2")
        local charge = H.score("b", "knight", "melee", nil, { charging = true })
        assert.is_true(math.abs(seen - 0.8 * charge) < 1e-9)
    end)

    it("SC8: an enemy goal's value is ENEMY_GOAL_WEIGHT x kill value / (1 + eta)", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        -- Boar (kill value 3.5) one activation out, Mauler (5.5) two:
        -- 3.5 / 2 = 1.75 < 5.5 / 3 = 1.83 -> the Mauler. A 1 + 3 x eta
        -- divisor would flip it (3.5 / 4 = 0.875 > 5.5 / 7 = 0.786).
        card_unit("boar", "player1", { 0, 1, 12.5 }, BOAR)
        card_unit("mauler", "player1", { -20, 1, 0 }, MAULER)
        Bot.set_level("player2", "hard")
        assert.are.equal(1, Bot._H.eta("me", 12.5 - 1.5 - 1))
        assert.are.equal(2, Bot._H.eta("me", 20 - 1.5 - 1))
        assert.are.equal("mauler", Bot.move_goal("me").id)
    end)

    it("BD2: a tie on cost bids the alphabetically first card", function()
        State.players.player2.hand = { "Unmake", "Duplicate", "Twin Flames" }
        husk("h", { -10, 1, -10 })
        husk("h2", { -12, 1, -6 })
        State.deployment_zone = nil
        Bot.set_level("player2", "hard")
        local d = { type = "setup_bid", player_key = "player2", context = {} }
        assert.are.equal("bid Duplicate", labels(Bot.decision_answers(d))[1])
    end)

    it("MM2: the assignment memo is per seat", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 0, 1, 10 }, RAIDER)
        husk("h", { 4, 1, 5 })
        local both = H.run("player2", "spec", function()
            return { H.assignment("player1"), H.assignment("player2") }
        end)
        local a1, a2 = both[1], both[2]
        assert.are.equal("h", a1.a)
        assert.are.equal("h", a2.b, "seat 2's own assignment, not seat 1's memo")
    end)

    it("SC10: the menu's spell-overlap threshold is 0.9 (a 0.5 kill keeps the spell)", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("weak", "player1", { 1.6, 1, 0 }, KNIGHT, 6)
        State.players.player2.hand = { "Unmake" }
        activate("me")
        Bot.set_level("player2", "hard")
        local _, p = H.plain("me", "weak", "melee", 2)
        assert.is_true(p > 0.2 and p < 0.9, "fixture: the unit's own kill chance sits between 0.2 and 0.9: " .. p)
        assert.is_not_nil(index_of(menu_labels("me"), "cast Unmake"))
    end)
end)

describe("S89 fix round 2 -- the retaliation guard", function()
    local function ranged(list)
        for _, a in ipairs(list) do
            local v = type(a.value) == "table" and a.value
            if v and v.action == "attack" and v.attack_type == "ranged" then
                return true
            end
        end
        return false
    end

    it("RG1: the threshold is 0.25 -- a 0.3-0.7 death chance already stops the shot", function()
        card_unit("me", "player2", { 0, 1, 0 }, CROSSBOW, 3)
        card_unit("adj", "player1", { 1.6, 1, 0 }, MAULER)
        card_unit("far", "player1", { 0, 1, 6 }, MAULER, 3)
        activate("me")
        Bot.set_level("player2", "hard")
        local p = H.retaliation_death_p("me")
        assert.is_true(p > 0.3 and p < 0.7, "fixture: the death chance sits between the two values: " .. p)
        assert.is_false(ranged(Bot.decision_answers(menu("me"))))
    end)

    it("two retaliators combine: each alone below 0.25, together above", function()
        card_unit("me", "player2", { 0, 1, 0 }, CROSSBOW, 5)
        card_unit("e1", "player1", { 1.6, 1, 0 }, MAULER)
        card_unit("far", "player1", { 0, 1, 6 }, MAULER, 3)
        activate("me")
        local one = H.retaliation_death_p("me")
        assert.is_true(one < 0.25, "fixture: one retaliator alone is below the bar: " .. one)
        card_unit("e2", "player1", { -1.6, 1, 0 }, MAULER)
        local two = H.retaliation_death_p("me")
        assert.is_true(two >= 0.25, "two together: " .. two)
        -- The engine's own retaliator set: both engaged enemies.
        Engagement.update()
        assert.are.equal(2, #Engagement.check_retaliation("me", "ranged_attack").retaliators)
        Bot.set_level("player2", "hard")
        assert.is_false(ranged(Bot.decision_answers(menu("me"))))
    end)

    it("an enemy the engine offers no free hit (across a tall wall) is not counted", function()
        card_unit("me", "player2", { 0, 1, 0 }, CROSSBOW, 2)
        card_unit("adj", "player1", { 1.6, 1, 0 }, MAULER)
        local poly = { { 0.75, -3 }, { 0.85, -3 }, { 0.85, 3 }, { 0.75, 3 } }
        Terrain.register_terrain({
            guid = "wall_rg",
            card_name = "Wall",
            position = { 0.8, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 0.8, 0 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        Engagement.update()
        local engine = #Engagement.check_retaliation("me", "ranged_attack").retaliators
        assert.are.equal(0, engine, "fixture: no free hit across the wall")
        assert.are.equal(0, H.retaliation_death_p("me"))
    end)

    it("a ranged attack SKILL is guarded too (it provokes the same free hits)", function()
        card_unit("me", "player2", { 0, 1, 0 }, "Athan, Prime Decimator", 2) -- Focused Blast
        card_unit("adj", "player1", { 1.6, 1, 0 }, MAULER)
        card_unit("far", "player1", { 0, 1, 9 }, MAULER, 3)
        activate("me")
        local function has_blast(list)
            for _, a in ipairs(list) do
                local v = type(a.value) == "table" and a.value
                if v and v.action == "skill" and v.skill_name == "Focused Blast" then
                    return true
                end
            end
            return false
        end
        assert.is_true(has_blast(Bot.decision_answers(menu("me"))), "fixture: Normal offers it")
        Bot.set_level("player2", "hard")
        assert.is_true(H.retaliation_death_p("me") >= 0.25)
        assert.is_false(has_blast(Bot.decision_answers(menu("me"))))
    end)
end)

describe("S89 fix round 2 -- the conditional setup bid (ruling M4-ctl-6)", function()
    it("no corner worth the card: Hard bids like Normal; a corner worth it: the costliest", function()
        State.players.player2.hand = { RAIDER, "Unmake", "Twin Flames" }
        local d = { type = "setup_bid", player_key = "player2", context = {} }
        Bot.set_level("player2", "hard")
        assert.are.equal("bid Twin Flames", labels(Bot.decision_answers(d))[1], "no husks: net 0")
        assert.is_nil((Bot._level_hits.player2 or {}).bid)
        husk("h", { -10, 1, -10 }) -- within reach of corner 4 only (net 1)
        assert.are.equal(1, Bot.corner_rows()[1].net)
        assert.are.equal("bid Twin Flames", labels(Bot.decision_answers(d))[1], "net 1 < BID_MIN_NET 2")
        husk("h2", { -12, 1, -6 }) -- net 2
        assert.are.equal(2, Bot.corner_rows()[1].net)
        assert.are.equal("bid Unmake", labels(Bot.decision_answers(d))[1])
        assert.is_true((Bot._level_hits.player2.bid or 0) > 0)
        Bot.set_level("player2", "normal")
        assert.are.equal("bid Twin Flames", labels(Bot.decision_answers(d))[1], "Normal: always the cheapest")
    end)

    it("corner_order is unchanged by the split (its zones are corner_rows' zones)", function()
        husk("h", { -10, 1, -10 })
        local z = {}
        for _, r in ipairs(Bot.corner_rows()) do
            table.insert(z, r.zone)
        end
        assert.are.same(z, Bot.corner_order())
        assert.are.equal(4, z[1])
    end)
end)

describe("S89 fix round 2 -- SPELL_TARGET_OVERLAP_P", function()
    it("a kill the unit makes itself only at 0.2-0.9 is NOT demoted below another kill", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("knight", "player1", { 1.6, 1, 0 }, KNIGHT, 6)
        card_unit("boar", "player1", { 0, 1, 8 }, BOAR, 5)
        activate("me")
        menu_labels("me")
        Bot.set_level("player2", "hard")
        local _, p = Bot._H.plain("me", "knight", "melee", 2)
        assert.is_true(p > 0.2 and p < 0.9, "fixture: " .. p)
        Bot._cast_plan = { pk = "player2", card_name = "Unmake", harmful = true }
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Unmake", valid_targets = { "boar", "knight" }, max_targets = 1 },
        }
        assert.are.equal("target knight", labels(Bot.decision_answers(d))[1])
    end)
end)
