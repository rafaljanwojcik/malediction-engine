-- S96 (Stage 3 milestone 7): seeker-specific Hard play (lua/bot.lua "M7").
--
-- Every lever is Hard-only, keyed on a live skill or a card name (never a
-- seeker), behind a Bot.HARD switch and a Bot.HARD.OFF.* ablation key. Each
-- example pins Normal unchanged beside the Hard answer. Every unit and card is
-- a REAL CARD_DB row:
--   Kar-Mamok               seeker, ACC 2, DEF 12, HP 14, Shielded 2 (refreshed only)
--   Griza, Lingering Wound  seeker, Spirit Master (1 AP proxy attack, 6")
--   Tragedy of Greed        Spirit, HP 8
--   Boneclaw Raider         DEF 12, HP 12, ACC 2, POW 4/2, SPD 6
--   Cabra Mauler            DEF 11, HP 12, ACC 3, POW 3/2, SPD 6
--   Rush of Salvation, Arcane Mirroring, Echo of Sarstan: reaction-only swifts
--   with no chooser branch; Ward of Valcaris (allies ward), Neutralizing Ward,
--   Reversion (counters): reaction swifts it plays.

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

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"
local KAR = "Kar-Mamok"
local GRIZA = "Griza, Lingering Wound"
local GREED = "Tragedy of Greed"

local function off(key)
    Bot.HARD.OFF[key] = true
    finally(function()
        Bot.HARD.OFF[key] = nil
    end)
end

---S100 stage 2 AMENDMENT: the S100 reaction levers (Bot.TUNE keys
---"react_rush" / "react_mirror") make Rush of Salvation and Arcane Mirroring
---playable -- so no longer spare -- at a Hard seat. These M7-G4 examples pin
---the spare rule itself, so they run the seat without those two levers.
local function old_reactions(pk)
    Bot.TUNE_OFF[pk] = { react_rush = true, react_mirror = true }
    finally(function()
        Bot.TUNE_OFF[pk] = nil
    end)
end

local function order_now(pk)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    return Bot.unit_order(pk)
end

local function last(list)
    return list[#list]
end

-- =========================================================================
describe("S96 M7-G4 -- a reaction swift the chooser never plays is spare for Hard", function()
    it("G4-1. Rush / Arcane Mirroring / Echo of Sarstan unplayed; a ward and the counters played", function()
        local M7 = Bot._M7
        assert.is_true(M7.reaction_unplayed("Rush of Salvation"))
        assert.is_true(M7.reaction_unplayed("Arcane Mirroring"))
        assert.is_true(M7.reaction_unplayed("Echo of Sarstan"))
        assert.is_false(M7.reaction_unplayed("Ward of Valcaris"))
        assert.is_false(M7.reaction_unplayed("Neutralizing Ward"))
        assert.is_false(M7.reaction_unplayed("Reversion"))
        assert.is_false(M7.reaction_unplayed("Dilemma of Fate"), "not a reaction swift")
    end)

    it("G4-2. Bot.dead_for: spare at Hard, live at Normal (m6_dead_spell unchanged), live with OFF.spare", function()
        old_reactions("player2")
        assert.is_false(Bot.m6_dead_spell("Rush of Salvation"), "Normal's predicate is unchanged")
        assert.is_false(Bot.dead_for("player2", "Rush of Salvation"), "Normal seat")
        Bot.set_level("player2", "hard")
        assert.is_true(Bot.dead_for("player2", "Rush of Salvation"))
        assert.is_false(Bot.dead_for("player2", "Ward of Valcaris"), "a ward the chooser plays stays live")
        off("spare")
        assert.is_false(Bot.dead_for("player2", "Rush of Salvation"))
    end)

    it("G4-3. the Hard initiative bid spends Rush of Salvation; Normal (behind) bids nothing with it", function()
        old_reactions("player2")
        table.insert(State.players.player2.hand, "Rush of Salvation")
        State.players.player1.mastery = 10
        assert.is_nil(Bot._M6S1.spare_bid("player2"), "Normal: Rush is not spare")
        Bot.set_level("player2", "hard")
        assert.are.equal("Rush of Salvation", Bot._H.initiative_card("player2"))
        off("spare")
        assert.is_nil(Bot._H.initiative_card("player2"))
    end)

    it("G4-4. the Hard discard rank puts Arcane Mirroring in the dead tier; Normal ranks it by cost", function()
        old_reactions("player2")
        local S3 = Bot._M6S3
        assert.are_not.equal(0, (S3.card_rank("Arcane Mirroring", 0, false, "player2")), "Normal: a live card")
        Bot.set_level("player2", "hard")
        assert.are.equal(0, (S3.card_rank("Arcane Mirroring", 0, false, "player2")), "Hard: tier 0 (dead)")
        local h = S3.discard_order("player2", { "Ward of Valcaris", "Arcane Mirroring" })
        assert.are.equal("Arcane Mirroring", h[1])
    end)

    it("G4-5. Spelleater eats Rush of Salvation for Hard only", function()
        old_reactions("player2")
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER, 5)
        local S2 = Bot._M6S2
        assert.is_nil(S2.spelleater_pick("me", "player2", { "Rush of Salvation" }))
        Bot.set_level("player2", "hard")
        assert.are.equal("Rush of Salvation", S2.spelleater_pick("me", "player2", { "Rush of Salvation" }))
    end)
end)

-- =========================================================================
describe("S96 M7-L1 -- a refreshed Shielded unit activates last unless it can kill", function()
    local function board(foe_hp)
        card_unit("kar", "player2", { 0, 1, 0 }, KAR)
        card_unit("raider", "player2", { 0, 1, 12 }, RAIDER)
        card_unit("foe", "player1", { 1.9, 1, 0 }, MAULER, foe_hp)
        card_unit("foe2", "player1", { -14, 1, -14 }, MAULER)
    end

    it("L1-1. Normal activates Kar-Mamok first (it can attack); Hard puts it last", function()
        board()
        -- S107 (amended): the round plan (key "round_plan") holds a live
        -- Shielded unit back at Normal too; the pre-S107 Normal order is the
        -- fixture.
        Bot.TUNE_OFF.player2 = { round_plan = true }
        local n = order_now("player2")
        Bot.TUNE_OFF.player2 = nil
        assert.are.equal("kar", n[1], "fixture: Normal's attacker first")
        Bot.set_level("player2", "hard")
        assert.are.equal("kar", last(order_now("player2")))
        off("shielded")
        -- S107 (amended): the round plan holds a `hold` unit (Shielded) back
        -- on its own; the pre-M7 order needs it off too.
        Bot.TUNE_OFF.player2 = { round_plan = true }
        assert.are.equal("kar", order_now("player2")[1], "OFF.shielded: the pre-M7 Hard order")
        Bot.TUNE_OFF.player2 = nil
    end)

    it("L1-2. a likely kill (a 1-HP foe in reach) lets it go first", function()
        board(1)
        Bot.set_level("player2", "hard")
        assert.are.equal("kar", order_now("player2")[1])
    end)

    it("L1-3. an exhausted Kar-Mamok's Shielded is not live, so it is not held back", function()
        board()
        Bot.set_level("player2", "hard")
        assert.is_true(Bot._M7.order_late("player2", "kar"))
        State.units.kar.exhausted = true
        assert.is_false(Bot._M7.order_late("player2", "kar"))
    end)
end)

-- =========================================================================
describe("S96 M7-G1 -- the Spirit general stands behind its Spirits", function()
    local function board()
        card_unit("griza", "player2", { 0, 1, 0 }, GRIZA)
        card_unit("greed", "player2", { 0, 1, 8 }, GREED)
        card_unit("foe", "player1", { 0, 1, 14 }, RAIDER)
    end

    it("G1-1. Normal walks Griza to the enemy; Hard to SPIRIT_STANDOFF behind its front Spirit", function()
        board()
        assert.are.equal("foe", Bot.move_goal("griza").id)
        Bot.set_level("player2", "hard")
        local g = Bot.move_goal("griza")
        assert.are.equal("ally", g.kind)
        assert.are.equal("greed", g.id)
        assert.is_true(g.radius > Bot.HARD.SPIRIT_STANDOFF, "the Spirit's base plus the standoff")
        -- the sampled moves stop short of the Spirit (inside Spirit Master's 6")
        for _, m in ipairs(Bot.sample_moves("griza", g)) do
            assert.is_true(m.remaining > Bot.HARD.SPIRIT_STANDOFF)
        end
        off("spirit")
        assert.are.equal("enemy", Bot.move_goal("griza").kind)
    end)

    it("G1-2. with no Spirit ally on the board the enemy goal stands", function()
        card_unit("griza", "player2", { 0, 1, 0 }, GRIZA)
        card_unit("raider", "player2", { 0, 1, 8 }, RAIDER)
        card_unit("foe", "player1", { 0, 1, 14 }, RAIDER)
        Bot.set_level("player2", "hard")
        assert.are.equal("foe", Bot.move_goal("griza").id)
    end)

    it("G1-3. Hard activates Griza after a refreshed Spirit; once the Spirit is spent, she is not held", function()
        card_unit("griza", "player2", { 0, 1, 10 }, GRIZA)
        card_unit("greed", "player2", { 0, 1, 4 }, GREED)
        card_unit("foe", "player1", { 0, 1, 16 }, RAIDER)
        -- S111 (amended): with "group_attack" the fight plan's set-up (the
        -- Tragedy) already goes before its king at Normal; the fixture reads
        -- the order this M7 rule changes, with that key off.
        Bot.TUNE_OFF.player2 = { group_attack = true }
        assert.are.equal("griza", order_now("player2")[1], "fixture: Normal starts with Griza")
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "hard")
        assert.are.equal("griza", last(order_now("player2")))
        State.units.greed.exhausted = true
        assert.is_false(Bot._M7.order_late("player2", "griza"))
    end)

    it("G1-3b. a refreshed NON-Spirit ally does not hold Griza back", function()
        card_unit("griza", "player2", { 0, 1, 10 }, GRIZA)
        card_unit("raider", "player2", { 0, 1, 4 }, RAIDER)
        card_unit("foe", "player1", { 0, 1, 16 }, RAIDER)
        Bot.set_level("player2", "hard")
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        assert.is_false(Bot._M7.order_late("player2", "griza"))
    end)

    it("G1-5. a careful (relic-carrying) Griza: the Spirit goal ships; CAREFUL_RETREAT on, the retreat wins", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        board()
        table.insert(State.units.griza.attachments, "Boots of Celerity")
        assert.are.equal("relic", CARD_DB["Boots of Celerity"].card_type, "fixture: a real relic")
        Bot.set_level("player2", "hard")
        assert.is_false(Bot.HARD.CAREFUL_RETREAT, "the shipped S89 default")
        assert.are.equal("ally", Bot.move_goal("griza").kind, "shipped: the Spirit goal")
        Bot.HARD.CAREFUL_RETREAT = true
        finally(function()
            Bot.HARD.CAREFUL_RETREAT = false
        end)
        assert.are.equal("retreat", Bot.move_goal("griza").kind, "the switch on: the corner before the Spirit")
    end)

    it("G1-4. a unit without Spirit Master never takes the ally goal", function()
        card_unit("raider", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("greed", "player2", { 0, 1, 8 }, GREED)
        card_unit("foe", "player1", { 0, 1, 14 }, RAIDER)
        Bot.set_level("player2", "hard")
        assert.are.equal("enemy", Bot.move_goal("raider").kind)
    end)
end)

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

-- =========================================================================
describe("S96 M7-Lo -- a Hard seat holding two counters counters a 3-cost spell", function()
    it(
        "Lo-1. the threshold: 4 at Normal and at Hard with one counter; 3 at Hard with two; 4 with OFF.counter",
        function()
            local M7 = Bot._M7
            State.players.player2.hand = { "Neutralizing Ward", "Reversion" }
            assert.are.equal(4, M7.counter_min("player2"), "Normal")
            Bot.set_level("player2", "hard")
            assert.are.equal(3, M7.counter_min("player2"))
            State.players.player2.hand = { "Neutralizing Ward", "Ward of Valcaris" }
            assert.are.equal(4, M7.counter_min("player2"), "a ward is not a counter")
            State.players.player2.hand = { "Neutralizing Ward", "Neutralizing Ward" }
            off("counter")
            assert.are.equal(4, M7.counter_min("player2"))
        end
    )
end)

-- =========================================================================
describe("S96 M7-G3 -- a fragile relic carrier holds still (REJECTED: off by default)", function()
    local RELIC = "Boots of Celerity"
    before_each(function()
        Bot.HARD.FRAGILE_CARRIER = true
    end)
    after_each(function()
        Bot.HARD.FRAGILE_CARRIER = false
    end)

    it("G3-0. the shipped default never holds a carrier back (measured -9 net over all ten seekers)", function()
        Bot.HARD.FRAGILE_CARRIER = false
        card_unit("me", "player2", { 0, 1, 0 }, GREED)
        card_unit("foe", "player1", { 0, 1, 14 }, RAIDER)
        table.insert(State.units.me.attachments, RELIC)
        Bot.set_level("player2", "hard")
        assert.is_false(Bot._M7.fragile_carrier("me"))
    end)

    it("G3-1. a Hard carrier at 10 HP or less, unengaged, holds; Normal's menu keeps its moves", function()
        card_unit("me", "player2", { 0, 1, 0 }, GREED)
        card_unit("foe", "player1", { 0, 1, 14 }, RAIDER)
        table.insert(State.units.me.attachments, RELIC)
        assert.are.equal("relic", CARD_DB[RELIC].card_type, "fixture: a real relic")
        activate("me")
        assert.is_not_nil(index_of(menu_labels("me"), "move"), "Normal moves the carrier")
        Bot.set_level("player2", "hard")
        assert.is_true(Bot._M7.fragile_carrier("me"))
        assert.is_nil(index_of(menu_labels("me"), "move"), "Hard: the carrier holds")
        off("carrier")
        assert.is_not_nil(index_of(menu_labels("me"), "move"))
    end)

    it("G3-2. not fragile: no relic, more than FRAGILE_HP health, or engaged", function()
        local M7 = Bot._M7
        card_unit("plain", "player2", { 0, 1, 0 }, GREED)
        card_unit("big", "player2", { 6, 1, 0 }, RAIDER)
        card_unit("fight", "player2", { -8, 1, 0 }, GREED)
        card_unit("foe", "player1", { -8, 1, 1.6 }, RAIDER)
        table.insert(State.units.big.attachments, RELIC)
        table.insert(State.units.fight.attachments, RELIC)
        Engagement.update()
        Bot.set_level("player2", "hard")
        assert.is_false(M7.fragile_carrier("plain"), "no relic")
        assert.is_false(M7.fragile_carrier("big"), "12 HP")
        assert.is_false(M7.fragile_carrier("fight"), "engaged")
        State.units.big.health = 10
        assert.is_true(M7.fragile_carrier("big"))
    end)
end)

-- =========================================================================
describe("S96 M7-It -- the Hard bearer fit of four items", function()
    it(
        "It-1. Umberland Lantern goes to the basic Spirit, not the legendary Seeker (Normal: the harder hitter)",
        function()
            card_unit("griza", "player2", { 0, 1, 0 }, GRIZA)
            card_unit("greed", "player2", { 0, 1, 4 }, GREED)
            card_unit("foe", "player1", { 0, 1, 14 }, RAIDER)
            local M6S1 = Bot._M6S1
            assert.are.equal(
                "griza",
                M6S1.rank_targets("player2", "Umberland Lantern", { "griza", "greed" })[1].unit_id
            )
            Bot.set_level("player2", "hard")
            assert.are.equal(
                "greed",
                M6S1.rank_targets("player2", "Umberland Lantern", { "griza", "greed" })[1].unit_id
            )
            off("items")
            assert.are.equal(
                "griza",
                M6S1.rank_targets("player2", "Umberland Lantern", { "griza", "greed" })[1].unit_id
            )
        end
    )

    it("It-2. Feral Gauntlets: +50 for a melee bearer only; Great Shield: +1 per ally within 1 inch", function()
        local M7 = Bot._M7
        card_unit("melee", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("shot", "player2", { 8, 1, 0 }, "Citadel Crossbowman")
        card_unit("mate", "player2", { 1.4, 1, 0 }, RAIDER)
        Bot.set_level("player2", "hard")
        assert.are.equal(50, M7.item_fit("player2", "Feral Gauntlets", "melee", 0))
        assert.are.equal(0, M7.item_fit("player2", "Feral Gauntlets", "shot", 0))
        assert.are.equal(1, M7.item_fit("player2", "Great Shield", "melee", 0))
        assert.are.equal(0, M7.item_fit("player2", "Great Shield", "shot", 0))
        assert.are.equal(7, M7.item_fit("player2", "Hunter's Bow", "shot", 7), "any other item: unchanged")
    end)

    it("It-4. Umberland Lantern's three tiers: basic +200, elite +100, legendary +0", function()
        local M7 = Bot._M7
        card_unit("greed", "player2", { 0, 1, 0 }, GREED)
        card_unit("raider", "player2", { 6, 1, 0 }, RAIDER)
        card_unit("griza", "player2", { 12, 1, 0 }, GRIZA)
        assert.are.equal("elite", CARD_DB[RAIDER].rank, "fixture: an elite")
        Bot.set_level("player2", "hard")
        assert.are.equal(200, M7.item_fit("player2", "Umberland Lantern", "greed", 0))
        assert.are.equal(100, M7.item_fit("player2", "Umberland Lantern", "raider", 0), "elite: Flying only")
        assert.are.equal(0, M7.item_fit("player2", "Umberland Lantern", "griza", 0))
    end)

    it("It-5. Great Shield counts an ally within 1 inch (rim), not one 2 inches away", function()
        local M7 = Bot._M7
        card_unit("bearer", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("mate", "player2", { 20, 1, 0 }, RAIDER)
        local rims = Movement.base_radius_of(State.units.bearer) + Movement.base_radius_of(State.units.mate)
        State.units.mate.position = { Movement.to_tts(rims + 2), 1, 0 }
        Bot.set_level("player2", "hard")
        assert.are.equal(0, M7.item_fit("player2", "Great Shield", "bearer", 0), "2 inches: not nearby")
        State.units.mate.position = { Movement.to_tts(rims + 0.5), 1, 0 }
        assert.are.equal(1, M7.item_fit("player2", "Great Shield", "bearer", 0), "half an inch: nearby")
        -- S96 verifier: pin the 1" boundary itself, so a reach of 1.5" (or 0.8") reads red.
        State.units.mate.position = { Movement.to_tts(rims + 1.2), 1, 0 }
        assert.are.equal(0, M7.item_fit("player2", "Great Shield", "bearer", 0), "1.2 inches: not nearby")
        State.units.mate.position = { Movement.to_tts(rims + 0.9), 1, 0 }
        assert.are.equal(1, M7.item_fit("player2", "Great Shield", "bearer", 0), "0.9 inches: nearby")
    end)

    it("It-3. Avakran Flute counts only allies of the bearer's rank or lower", function()
        local M7 = Bot._M7
        card_unit("boss", "player2", { 0, 1, 0 }, GRIZA)
        card_unit("pawn", "player2", { 3, 1, 0 }, GREED)
        card_unit("elite", "player2", { -3, 1, 0 }, RAIDER)
        Bot.set_level("player2", "hard")
        local boss = M7.item_fit("player2", "Avakran Flute", "boss", 0)
        local pawn = M7.item_fit("player2", "Avakran Flute", "pawn", 0)
        assert.is_true(boss >= 200, "the legendary reaches both")
        assert.is_true(pawn < 100, "the basic reaches neither (an elite and a legendary)")
    end)
end)

-- =========================================================================
describe("S96 M7-Re -- the Hard item reserve keeps only a unit the next refresh can pay (REJECTED: off)", function()
    before_each(function()
        Bot.HARD.ITEM_RESERVE_REACH = true
    end)
    after_each(function()
        Bot.HARD.ITEM_RESERVE_REACH = false
    end)

    it("Re-0. the shipped default is M6-S4-1's reserve (measured neutral: Auric 67.0 % off vs 66.5 % on)", function()
        Bot.HARD.ITEM_RESERVE_REACH = false
        State.round = 1
        State.players.player2.echo = 2
        State.players.player2.hand = { "Rogarth, the Breaker", "Great Shield" }
        Bot.set_level("player2", "hard")
        assert.are.equal(9, Bot._H.item_reserve("player2"))
    end)

    it("Re-1. round 1, 2 echo, Rogarth (9) in hand: 2 + ECHO_FORMULA(2) = 6 cannot reach it -- no reserve", function()
        State.round = 1
        State.players.player2.echo = 2
        State.players.player2.hand = { "Rogarth, the Breaker", "Great Shield" }
        assert.are.equal("unit", CARD_DB["Rogarth, the Breaker"].card_type, "fixture: a real unit card")
        Bot.set_level("player2", "hard")
        assert.are.equal(0, Bot._H.item_reserve("player2"), "9 > 2 + ECHO_FORMULA(2)")
        off("item_reach")
        assert.are.equal(
            CARD_DB["Rogarth, the Breaker"].echo_cost,
            Bot._H.item_reserve("player2"),
            "M6-S4-1: the cheapest unit"
        )
    end)

    it("Re-2. a unit the next refresh reaches is still kept (8 echo + round 5's gain covers Rogarth)", function()
        State.round = 4
        State.players.player2.echo = 8
        State.players.player2.hand = { "Rogarth, the Breaker", "Great Shield" }
        Bot.set_level("player2", "hard")
        assert.are.equal(CARD_DB["Rogarth, the Breaker"].echo_cost, Bot._H.item_reserve("player2"))
    end)
end)
