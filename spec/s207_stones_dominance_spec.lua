-- S207 (Nar'Tak stage 10): Guise of the Videre's Stone's Dominance.
--
--   Guise of the Videre (Legacy, Legendary, Nar'Tak Bluebane's; starting echo 20): "Stone's Dominance: Once per
--   activation, whenever an attack of an ally you own deals 5+ damage, gain 1 echo. Once per activation, whenever an
--   attack of an ally you own deals 8+ damage, you may draw a card."
--
-- Builder's rulings (docs/decisions.md, Nar'Tak stage 10): any attack made by a unit the legacy's owner owns counts,
-- in any activation; each half has its own once-per-activation latch on the activation record (an attack outside
-- any activation uses a latch on the seat, cleared when the next activation starts); the damage counted is what the
-- attack DEALT to its target after reductions, an absorb and overkill included (Trial of Stone's FAQ reading: the
-- engine's damage tally), its riders (Rend) included, separate effects (a splash, a second attack) not; one attack
-- can trigger both halves; the echo is automatic; the draw is a "may" (Hammerhaft's Heritage's precedent asks), an
-- `ability_choice` with source "Stone's Dominance"; a declined draw does not use the half up; an empty deck: no
-- offer and the half is not used up; an undriven bot seat declines.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local GUISE = "Guise of the Videre"
local NARTAK = "Nar'Tak Bluebane" -- ACC 4, POW 6/2: hit 6, critical hit 8
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12
local SIRO = "Siro, Hand of Law" -- DEF 13, HP 16, no damage reduction
local BEHEMOTH = "Behemoth Khuyakine" -- DEF 12, HP 14, Resistance 1
local RAVAGER = "Anga Ravager" -- POW 4/2, Rend 4
local BERSERKER = "Bloodfrenzy Berserker" -- Wild Strike: -2 ACC, +2 damage on a hit
local SENTINEL = "Arcane Sentinel" -- Overwatch 2, RNG 10
local HUNTER = "Striga Hunter" -- Spellbreaker 1
local HEAL = "Healing Light"
local FILLER = "Valorous Command"

local said
local real_print

local function reset_all()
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
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.deck = { FILLER, FILLER, FILLER }
    State.players.player2.deck = { FILLER, FILLER, FILLER }
    State.players.player1.echo = 0
    State.players.player2.echo = 0
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

local function guise(pk)
    State.players[pk].legacy_card = GUISE
    EffectRegistry.register_legacy(pk, GUISE)
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function pending()
    return State.pending_decision
end

local function is_draw_offer(d)
    return d ~= nil and d.type == "ability_choice" and d.context and d.context.source == "Stone's Dominance"
end

local function echo(pk)
    return State.players[pk or "player1"].echo
end

local function hand_n(pk)
    return #State.players[pk or "player1"].hand
end

---Red's attacker `x` (card `card`) engaged with Blue's target `t` (card `tcard`, health `th`); `x` is activated.
local function duel(card, tcard, th, opts)
    opts = opts or {}
    card_unit("x", "player1", { 0, 1, 0 }, card)
    card_unit("t", "player2", { 1.6, 1, 0 }, tcard, th)
    if not opts.no_guise then
        guise("player1")
    end
    if not opts.no_activate then
        activate("x")
    end
end

local function attack(a, t, kind)
    local got = {}
    Actions.perform_attack(a, t, kind or "melee", function(r)
        got[#got + 1] = r
    end)
    return got
end

-- =========================================================================
describe("S207 SD0 -- the card", function()
    it("SD0a. Guise of the Videre is a supported legendary legacy with 20 echo and both skills", function()
        local cd = CARD_DB[GUISE]
        assert.is_table(cd, "in CARD_DB")
        assert.are.equal("legacy", cd.card_type)
        assert.are.equal("legendary", cd.rank)
        assert.are.equal(20, cd.echo_cost)
        assert.are.same({ "Stone's Dominance", "Bloodboil" }, { cd.skills[1].name, cd.skills[2].name })
        assert.is_truthy(SKILL_DB["Stone's Dominance"].levels[1]:find("deals 8+ damage, you may draw a card", 1, true))
        assert.is_truthy(SKILL_DB["Bloodboil"].levels[1]:find("Once per enemy activation", 1, true))
        assert.is_function(Legacies._handlers["Stone's Dominance"])
        assert.is_function(Legacies._handlers["Bloodboil"])
    end)
end)

-- =========================================================================
describe("S207 SD1 -- the thresholds, after reductions", function()
    it("SD1a. 4 damage: nothing (Raider's hit on Siro)", function()
        duel(RAIDER, SIRO)
        die(19)
        attack("x", "t")
        assert.are.equal(16 - 4, State.units.t.health, chat())
        assert.are.equal(0, echo())
        assert.is_false(is_draw_offer(pending()))
    end)

    it("SD1b. 5 damage after Resistance 1 (6 - 1): gain 1 echo, no draw offer", function()
        duel(NARTAK, BEHEMOTH)
        die(19)
        attack("x", "t")
        assert.are.equal(14 - 5, State.units.t.health, chat())
        assert.are.equal(1, echo())
        assert.is_false(is_draw_offer(pending()))
        assert.is_truthy(chat():find("Stone's Dominance", 1, true), chat())
    end)

    it("SD1c. control: 6 damage with no reduction is 5+ too; the opponent gains nothing", function()
        duel(NARTAK, SIRO)
        die(19)
        attack("x", "t")
        assert.are.equal(1, echo())
        assert.are.equal(0, echo("player2"))
    end)

    it("SD1d. 7 damage after Resistance 1 (critical 8 - 1): the echo, no draw offer", function()
        duel(NARTAK, BEHEMOTH)
        die(20)
        attack("x", "t")
        assert.are.equal(14 - 7, State.units.t.health, chat())
        assert.are.equal(1, echo())
        assert.is_false(is_draw_offer(pending()))
        assert.are.equal(0, hand_n())
    end)

    it("SD1e. 8 damage (critical, no reduction): the echo AND the draw offer, answered by drawing", function()
        duel(NARTAK, SIRO)
        die(20)
        attack("x", "t")
        assert.are.equal(16 - 8, State.units.t.health, chat())
        assert.are.equal(1, echo(), "both halves from one attack")
        local d = pending()
        assert.is_true(is_draw_offer(d), chat())
        assert.are.equal("player1", d.player_key)
        local keys = {}
        for _, o in ipairs(d.context.options) do
            keys[#keys + 1] = o.key
        end
        assert.are.same({ "draw", "decline" }, keys)
        State.resolve_decision("draw")
        assert.are.equal(1, hand_n())
        assert.are.equal(2, #State.players.player1.deck)
        assert.is_nil(pending())
    end)

    it("SD1f. the draw may be declined: no card", function()
        duel(NARTAK, SIRO)
        die(20)
        attack("x", "t")
        State.resolve_decision("decline")
        assert.are.equal(0, hand_n())
        assert.are.equal(1, echo())
    end)

    it("SD1g. overkill counts (Trial of Stone's reading): a critical 8 on a 3-health target offers the draw", function()
        duel(NARTAK, SIRO, 3)
        die(20)
        attack("x", "t")
        assert.is_nil(State.units.t, "defeated")
        assert.are.equal(1, echo())
        assert.is_true(is_draw_offer(pending()), chat())
    end)

    it("SD1h. the attack's riders count: Rend's 4 extra on the second hit (4 + 4 = 8)", function()
        duel(RAVAGER, SIRO)
        die(19)
        attack("x", "t")
        assert.are.equal(16 - 4, State.units.t.health)
        assert.are.equal(0, echo(), "the first hit: 4")
        attack("x", "t")
        assert.are.equal(16 - 4 - 8, State.units.t.health, chat())
        assert.are.equal(1, echo(), "the second hit: 4 + Rend 4")
        assert.is_true(is_draw_offer(pending()), chat())
    end)
end)

-- =========================================================================
describe("S207 SD2 -- once per activation, each half", function()
    it("SD2a. a second 5+ attack in the same activation gains nothing; the next activation gains again", function()
        duel(NARTAK, SIRO)
        die(19)
        attack("x", "t")
        assert.are.equal(1, echo())
        attack("x", "t")
        assert.are.equal(16 - 12, State.units.t.health, chat())
        assert.are.equal(1, echo(), "once per activation")
        Actions.end_activation()
        card_unit("y", "player1", { 0, 1, -1.6 }, NARTAK)
        card_unit("t2", "player2", { 1.6, 1, -1.6 }, SIRO)
        activate("y")
        attack("y", "t2")
        assert.are.equal(2, echo(), "a new activation")
    end)

    it("SD2b. the draw is once per activation; a second 8+ attack is not offered after a draw", function()
        duel(NARTAK, SIRO)
        die(20)
        attack("x", "t")
        State.resolve_decision("draw")
        attack("x", "t")
        assert.is_false(is_draw_offer(pending()), chat())
        assert.are.equal(1, hand_n())
    end)

    it("SD2c. a DECLINED draw does not use the half up: the next 8+ attack is offered again", function()
        duel(NARTAK, SIRO, 16)
        die(20)
        attack("x", "t")
        State.resolve_decision("decline")
        attack("x", "t")
        assert.is_true(is_draw_offer(pending()), chat())
        State.resolve_decision("draw")
        assert.are.equal(1, hand_n())
    end)

    it("SD2d. an empty deck: no offer, and the half is not used up", function()
        duel(NARTAK, SIRO)
        State.players.player1.deck = {}
        die(20)
        attack("x", "t")
        assert.is_false(is_draw_offer(pending()), chat())
        assert.is_nil(State.players.player1.deck_empty_loss)
        assert.are.equal(1, echo(), "the echo half is separate")
        State.players.player1.deck = { FILLER }
        attack("x", "t")
        assert.is_true(is_draw_offer(pending()), "offered once the deck has a card: " .. chat())
    end)

    it("SD2e. the echo half used at 5, the draw half still fires at 8 in the same activation", function()
        duel(NARTAK, SIRO, 16)
        die(19)
        attack("x", "t")
        assert.are.equal(1, echo())
        die(20)
        attack("x", "t")
        assert.are.equal(1, echo(), "no second echo")
        assert.is_true(is_draw_offer(pending()), chat())
    end)
end)

-- =========================================================================
describe("S207 SD3 -- every attack path", function()
    it("SD3a. a charge attack", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 9, 1, 0 }, SIRO)
        guise("player1")
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        Engagement.update()
        local r = Movement.base_radius_of(State.units.x) + Movement.base_radius_of(State.units.t)
        activate("x")
        die(19)
        Phases._action_charge_execute("x", "t", { 9 - r - 0.3, 1, 0 })
        assert.are.equal(16 - 6, State.units.t.health, chat())
        assert.are.equal(1, echo())
    end)

    it("SD3b. a skill attack (Wild Strike: 4 + 2 = 6)", function()
        duel(BERSERKER, SIRO)
        die(19)
        APSkills.use_skill("x", "Wild Strike", { "t" }, function() end)
        assert.are.equal(16 - 6, State.units.t.health, chat())
        assert.are.equal(1, echo())
    end)

    it("SD3c. a retaliation (in the ENEMY's activation): counted, inline", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 1.6, 1, 0 }, SIRO)
        guise("player1")
        activate("t")
        die(20)
        Combat.resolve_retaliation("x", "t", function() end, "retaliation")
        assert.are.equal(16 - 8, State.units.t.health, chat())
        assert.are.equal(1, echo())
        assert.is_true(is_draw_offer(pending()), chat())
        State.resolve_decision("draw")
        assert.are.equal(1, hand_n())
    end)

    it("SD3d. an Overwatch shot (+2 POW: 6)", function()
        card_unit("o", "player1", { 0, 1, 0 }, SENTINEL)
        card_unit("m", "player2", { 0, 1, 8 }, RAIDER)
        guise("player1")
        activate("m")
        die(19)
        Phases._action_move("m", { 0, 1, 6 })
        if pending() and pending().type == "overwatch" then
            State.resolve_decision({ overwatch = true })
        end
        assert.are.equal(12 - 6, State.units.m.health, chat())
        assert.are.equal(1, echo())
    end)

    it("SD3e. a Spellbreaker shot (+1 POW: 5)", function()
        card_unit("h", "player1", { 0, 1, 0 }, HUNTER)
        card_unit("a", "player2", { 0, 1, 6 }, RAIDER)
        card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
        guise("player1")
        State.players.player2.echo = 10
        State.players.player2.hand = { HEAL }
        activate("a")
        Spells.play_spell("player2", HEAL, { "b" }, function() end)
        assert.are.equal("Spellbreaker", pending() and pending().context.source, chat())
        die(19)
        State.resolve_decision("h")
        assert.are.equal(12 - 5, State.units.a.health, chat())
        assert.are.equal(1, echo())
    end)

    it("SD3f. Bloodboil's attack (6)", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("a", "player2", { 1.6, 1, 0 }, SIRO)
        card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
        guise("player1")
        State.players.player1.hand = { FILLER }
        State.players.player2.echo = 20
        State.players.player2.hand = { HEAL }
        activate("a")
        Spells.play_spell("player2", HEAL, { "b" }, function() end)
        assert.are.equal("Bloodboil", pending() and pending().context.source, chat())
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(16 - 6, State.units.a.health, chat())
        assert.are.equal(1, echo())
    end)

    it("SD3g. control: the opponent's attack does not count for the legacy's owner", function()
        card_unit("x", "player1", { 0, 1, 0 }, SIRO)
        card_unit("t", "player2", { 1.6, 1, 0 }, NARTAK)
        guise("player1")
        activate("t")
        die(20)
        attack("t", "x")
        assert.are.equal(16 - 8, State.units.x.health, chat())
        assert.are.equal(0, echo())
        assert.is_false(is_draw_offer(pending()))
    end)

    it("SD3h. a splash is not the attack's damage: Bombardment's 3 to another unit is not counted", function()
        local d = Combat.attack_dealt({ dealt_to = { t = 4, other = 3 } })
        assert.are.equal(4, d, "the highest single amount")
        assert.are.equal(0, Combat.attack_dealt({}))
        assert.are.equal(0, Combat.attack_dealt(nil))
    end)
end)

-- =========================================================================
describe("S207 SD3b -- more paths and the bookkeeping", function()
    it("SD3i. Trial of Stone's ally swing (6) counts for its caster; the defender's swing back is Blue's", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 1.6, 1, 0 }, SIRO)
        guise("player1")
        activate("x")
        State.players.player1.echo = 10
        State.players.player1.hand = { "Trial of Stone" }
        die(19)
        Spells.play_spell("player1", "Trial of Stone", { "x", "t" }, function() end)
        assert.are.equal(16 - 6, State.units.t.health, chat())
        assert.are.equal(10 - CARD_DB["Trial of Stone"].echo_cost + 1, echo(), chat())
    end)

    it("SD3j. an attacker gone by the time the outcome is read: the seat stamped on the attack decides", function()
        guise("player1")
        Legacies.stones_dominance_check("player1", {
            attacker_id = "gone",
            result = { dealt_to = { t = 6 }, dealt_by_owner = "player1" },
        })
        assert.are.equal(1, echo("player1"))
        Legacies.stones_dominance_check("player2", {
            attacker_id = "gone",
            result = { dealt_to = { t = 6 }, dealt_by_owner = "player1" },
        })
        assert.are.equal(0, echo("player2"), "control: not the other seat's")
        -- and the stamp is written while the attacker is on the table
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        local r = {}
        Combat.note_attack_dealt({ source_unit_id = "x", source_context = { attack = r } }, "t", 3)
        assert.are.equal("player1", r.dealt_by_owner)
        assert.are.same({ t = 3 }, r.dealt_to)
    end)

    it("SD3k. an Entrapped enemy the seat controls is not an ally it owns", function()
        duel(NARTAK, SIRO)
        State.units.x._entrapped_true_owner = "player2"
        die(19)
        attack("x", "t")
        assert.are.equal(16 - 6, State.units.t.health, chat())
        assert.are.equal(0, echo())
    end)

    it("SD3l. an absorber's share is booked to the unit it absorbed for (one figure, not two)", function()
        local r = {}
        Combat.note_attack_dealt({ source_context = { attack = r } }, "t", 3)
        Combat.note_attack_dealt({ source_context = { attack = r, absorbed_for = "t" } }, "absorber", 3)
        assert.are.same({ t = 6 }, r.dealt_to)
        assert.are.equal(6, Combat.attack_dealt(r))
    end)

    it("SD3m. the draw offer survives a prompt raised over it (rescued), and is answered after", function()
        duel(NARTAK, SIRO)
        die(20)
        attack("x", "t")
        assert.is_true(is_draw_offer(pending()))
        local other = {}
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player2",
            context = {},
            callback = function(c)
                other[#other + 1] = c
            end,
        })
        State.resolve_decision(5)
        assert.are.equal(1, #other)
        assert.is_true(is_draw_offer(pending()), "rescued: " .. chat())
        State.resolve_decision("draw")
        assert.are.equal(1, hand_n())
    end)
end)

-- =========================================================================
describe("S207 SD4 -- mirror match and seats", function()
    it("SD4a. both seats hold the legacy: each counts only its own units, with its own latch", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 1.6, 1, 0 }, NARTAK)
        guise("player1")
        guise("player2")
        activate("t")
        die(19)
        attack("t", "x")
        assert.are.equal(1, echo("player2"))
        assert.are.equal(0, echo("player1"))
        Combat.resolve_retaliation("x", "t", function() end, "retaliation")
        assert.are.equal(1, echo("player1"), "Red's own latch")
        assert.are.equal(1, echo("player2"))
    end)

    it("SD4b. registered twice (a reload re-registers): still one echo per attack", function()
        duel(NARTAK, SIRO)
        Legacies.register("player1", "Stone's Dominance")
        Legacies.register("player1", "Stone's Dominance")
        die(19)
        attack("x", "t")
        assert.are.equal(1, echo())
    end)

    it("SD4b2. registered twice: one draw offer per 8+ attack, not one per registration", function()
        duel(NARTAK, SIRO)
        Legacies.register("player1", "Stone's Dominance")
        Legacies.register("player1", "Stone's Dominance")
        local n = 0
        State._on_pending_decision = function(d)
            if is_draw_offer(d) then
                n = n + 1
            end
        end
        die(20)
        attack("x", "t")
        State.resolve_decision("decline")
        assert.are.equal(1, n, chat())
        assert.is_false(is_draw_offer(pending()), "no second offer queued")
    end)

    it("SD4e. two offers outstanding: a draw on the first withdraws the second (once per activation)", function()
        duel(NARTAK, SIRO, 16)
        card_unit("t2", "player2", { -1.6, 1, 0 }, SIRO)
        Engagement.update()
        die(20)
        attack("x", "t")
        assert.is_true(is_draw_offer(pending()))
        attack("x", "t2")
        State.resolve_decision("draw")
        assert.is_false(is_draw_offer(pending()), "the second offer is withdrawn: " .. chat())
        assert.are.equal(1, hand_n())
    end)

    it("SD4c. an undriven bot seat is not asked: no draw, and the echo still comes", function()
        duel(NARTAK, SIRO)
        State.bot_players = { player1 = true }
        State.set_bot_driving(false)
        die(20)
        attack("x", "t")
        assert.is_false(is_draw_offer(pending()), chat())
        assert.are.equal(1, echo())
        assert.are.equal(0, hand_n())
    end)

    it("SD4d. outside any activation: counted once, the seat's latch clears at the next activation start", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 1.6, 1, 0 }, SIRO)
        guise("player1")
        Engagement.update()
        State.current_activation = nil
        die(19)
        Combat.resolve_retaliation("x", "t", function() end, "retaliation")
        assert.are.equal(1, echo(), chat())
        Combat.resolve_retaliation("x", "t", function() end, "retaliation")
        assert.are.equal(1, echo(), "the idle latch")
        activate("t")
        Combat.resolve_retaliation("x", "t", function() end, "retaliation")
        assert.are.equal(2, echo(), "a new activation started")
    end)
end)

-- =========================================================================
-- Review fix F1: the latch is the one of the activation the attack was MADE in
-- (stamped on the attack's result when its damage is first booked), not the one
-- current when the queued priority-4 check runs -- a retaliation (Counterattack)
-- drained before the check can kill the attacker and end the activation.
local HELENA = "Helena, Bane of the Striga" -- POW 5/2, HP 18 (Demand Spell, Heavy)
local REVENANT = "Armored Revenant" -- Cleave, Counterattack; POW 4/2, HP 12

describe("S207 SD6 -- the activation the attack was made in", function()
    it("SD6a. a Counterattack that kills the attacker does not open a second echo in the same activation", function()
        duel(HELENA, SIRO)
        card_unit("r", "player2", { -1.6, 1, 0 }, REVENANT)
        Engagement.update()
        die(19)
        attack("x", "t")
        assert.are.equal(16 - 5, State.units.t.health, chat())
        assert.are.equal(1, echo(), "the first 5+ attack")
        State.units.x.health = 1
        attack("x", "r")
        -- Counterattack is a "may": answer it if asked
        for _ = 1, 4 do
            local d = pending()
            if d and d.player_key == "player2" then
                State.resolve_decision(d.type == "ability_choice" and "retaliate" or true)
            end
        end
        assert.is_nil(State.units.x, "the Counterattack killed the attacker: " .. chat())
        assert.are.equal(12 - 5, State.units.r.health, chat())
        assert.are.equal(1, echo(), "the same activation: no second echo -- " .. chat())
    end)

    it("SD6b. in Blue's activation, Red's second retaliation kills the active unit: no second echo for Red", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 1.6, 1, 0 }, SIRO)
        guise("player1")
        activate("t")
        local act = State.current_activation
        die(19)
        Combat.resolve_retaliation("x", "t", function() end, "retaliation")
        assert.are.equal(16 - 6, State.units.t.health, chat())
        assert.are.equal(1, echo(), chat())
        State.units.t.health = 3
        Combat.resolve_retaliation("x", "t", function() end, "retaliation")
        assert.is_nil(State.units.t, "the active unit is defeated: " .. chat())
        assert.are.equal(1, echo(), "Blue's activation already paid Red's echo -- " .. chat())
        assert.is_true(act.stones_dominance.player1.echo == true, "booked to Blue's activation record")
        assert.is_nil(State.players.player1.stones_dominance_idle, "not to the idle latch")
    end)

    it("SD6c. Red's retaliation in Blue's activation: the latch is that activation's even after it ended", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 1.6, 1, 0 }, HELENA)
        guise("player1")
        activate("t")
        local act = State.current_activation
        die(19)
        -- Blue's attack: Red's Nar'Tak retaliates (6, counted in Blue's activation)
        local r1 = {}
        Combat.note_attack_dealt({ source_unit_id = "x", source_context = { attack = r1 } }, "t", 6)
        assert.are.equal(act, r1.activation, "stamped with the activation current when the damage was booked")
        Actions.end_activation()
        assert.is_nil(State.current_activation)
        Legacies.stones_dominance_check("player1", { attacker_id = "x", result = r1 })
        assert.are.equal(1, echo(), chat())
        assert.is_true(act.stones_dominance.player1.echo == true)
        assert.is_nil(State.players.player1.stones_dominance_idle, "the ended activation's latch, not the idle one")
        -- a second attack of that same (ended) activation: no second echo
        local r2 = {}
        Combat.note_attack_dealt({ source_unit_id = "x", source_context = { attack = r2 } }, "t", 6)
        r2.activation = act
        Legacies.stones_dominance_check("player1", { attacker_id = "x", result = r2 })
        assert.are.equal(1, echo(), "the same activation's latch")
        -- an attack stamped outside any activation uses the idle latch
        local r3 = {}
        Combat.note_attack_dealt({ source_unit_id = "x", source_context = { attack = r3 } }, "t", 6)
        assert.is_false(r3.activation, "no activation: stamped false")
        Legacies.stones_dominance_check("player1", { attacker_id = "x", result = r3 })
        assert.are.equal(2, echo(), "the idle latch is its own window")
    end)

    it("SD6e. review fix F4: an offer waiting in the queue survives its activation ending, and is answered", function()
        duel(NARTAK, SIRO)
        die(20)
        attack("x", "t")
        assert.is_true(is_draw_offer(pending()))
        local other = {}
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player2",
            context = {},
            callback = function(c)
                other[#other + 1] = c
            end,
        })
        assert.is_false(is_draw_offer(pending()), "displaced into the queue")
        Actions.end_activation()
        assert.is_nil(State.current_activation)
        State.resolve_decision(5)
        assert.are.equal(1, #other)
        assert.is_true(is_draw_offer(pending()), "the earned draw is still offered: " .. chat())
        State.resolve_decision("draw")
        assert.are.equal(1, hand_n())
    end)

    it("SD6f. control: an offer whose draw was taken meanwhile is withdrawn", function()
        duel(NARTAK, SIRO, 16)
        card_unit("t2", "player2", { -1.6, 1, 0 }, SIRO)
        Engagement.update()
        die(20)
        attack("x", "t")
        attack("x", "t2")
        Actions.end_activation()
        State.resolve_decision("draw")
        assert.is_false(is_draw_offer(pending()), chat())
        assert.are.equal(1, hand_n())
    end)

    it("SD6d. the chat line names the attacker's card even when the attacker is gone", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        guise("player1")
        local r = {}
        Combat.note_attack_dealt({ source_unit_id = "x", source_context = { attack = r } }, "t", 6)
        State.units.x = nil
        Legacies.stones_dominance_check("player1", { attacker_id = "x", result = r })
        assert.are.equal(1, echo())
        assert.is_truthy(chat():find(NARTAK .. "'s attack dealt 6", 1, true), chat())
    end)
end)

-- =========================================================================
-- Review fix F3: the ruling "absorbed damage counts, prevented damage does not;
-- Rend's extra counts; Trial of Stone's swing back counts" through the real
-- attack path.
local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1, Resistance 1; HP 12
local THRICE = "Thrice Murdered" -- Phasing (a graze's damage is prevented); DEF 13?, HP 15
local DEFILER = "Barrow Defiler" -- POW 6/3
local MUQ = "Muq'Tovor, Bodybreaker" -- POW 5/3, Rend 5

describe("S207 SD7 -- absorbed, prevented, riders, swing back", function()
    it(
        "SD7a. a Protection absorb counts: a critical 8 absorbed, 7 suffered after Resistance -> echo, no draw",
        function()
            duel(NARTAK, SIRO)
            card_unit("s", "player2", { 1.6, 1, 1.6 }, SHIELDMAGE)
            Engagement.update()
            die(20)
            attack("x", "t")
            local d = pending()
            assert.are.equal("damage_absorb", d and d.type, chat())
            assert.are.equal("player2", d.player_key)
            State.resolve_decision({ absorb = true })
            assert.are.equal(16, State.units.t.health, "the target takes nothing: " .. chat())
            assert.are.equal(12 - 7, State.units.s.health, "the absorber suffers 8 - 1")
            assert.are.equal(1, echo(), "absorbed damage counts: " .. chat())
            assert.is_false(is_draw_offer(pending()), "7 is not 8+")
            assert.is_truthy(chat():find("attack dealt 7", 1, true), chat())
        end
    )

    it("SD7b. a fully prevented 5+ hit (Phasing on a 5-damage graze) counts nothing", function()
        duel(DEFILER, THRICE)
        -- the thing under test: a 5-damage graze (POW graze 3 + 2)
        Events.on_recipe("on_compute_stat", "stat_add", { "x", "pow_mod", 2 }, { source_id = "sd7b_pow", priority = 3 })
        local hp = State.units.t.health
        local graze = nil
        for v = 1, 20 do
            local r = Combat.resolve_attack("x", "t", "melee", v)
            if r.result_type == "graze" then
                graze = v
                assert.are.equal(5, r.damage, "fixture: a 5-damage graze")
                break
            end
        end
        assert.is_not_nil(graze, "fixture: some die value grazes")
        die(graze)
        attack("x", "t")
        Events.off("sd7b_pow")
        assert.are.equal(hp, State.units.t.health, "Phasing prevented it: " .. chat())
        assert.are.equal(0, echo(), "prevented damage does not count: " .. chat())
    end)

    it("SD7c. a Rush of Salvation absorber takes the hit and Rend's extra: both count (5 + 5 = 10)", function()
        -- Muq'Tovor (POW 5/3, Rend 5; not Relentless, so Rush may answer it --
        -- Anga Ravager prints Relentless)
        duel(MUQ, SIRO)
        card_unit("b", "player2", { 1.6, 1, 6 }, RAIDER)
        Engagement.update()
        die(19)
        attack("x", "t")
        assert.are.equal(16 - 5, State.units.t.health, chat())
        assert.are.equal(1, echo(), "the first hit (5): the echo half")
        assert.is_false(is_draw_offer(pending()))
        State.players.player2.hand = { "Rush of Salvation" }
        State.players.player2.echo = 20
        attack("x", "t")
        assert.is_table(pending(), "Rush offered: " .. chat())
        assert.is_false(is_draw_offer(pending()), "the window, not the draw: " .. chat())
        State.resolve_decision({ card_name = "Rush of Salvation" })
        State.resolve_decision({ target_id = "b" })
        State.resolve_decision({ destination = { 1.6, 1, 1.7 } })
        assert.are.equal(16 - 5, State.units.t.health, "the defender takes nothing more: " .. chat())
        assert.are.equal(12 - 10, State.units.b.health, "the absorber takes the hit and Rend's 5")
        assert.is_true(is_draw_offer(pending()), "10 dealt (8+): " .. chat())
    end)

    it("SD7d. mirror Trial of Stone: the defender's swing back counts for the defender's own Guise", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 1.6, 1, 0 }, NARTAK)
        guise("player1")
        guise("player2")
        activate("x")
        State.players.player1.echo = 10
        State.players.player1.hand = { "Trial of Stone" }
        die(19)
        Spells.play_spell("player1", "Trial of Stone", { "x", "t" }, function() end)
        assert.are.equal(State.units.t.max_health - 6, State.units.t.health, chat())
        assert.are.equal(State.units.x.max_health - 6, State.units.x.health, chat())
        assert.is_truthy(chat():find("Red gains 1 Echo", 1, true), chat())
        assert.are.equal(1, echo("player2"), "Blue's swing back (6) counts for Blue: " .. chat())
    end)
end)

-- =========================================================================
describe("S207 SD5 -- reload", function()
    local store
    local function deep(v)
        if type(v) ~= "table" then
            return v
        end
        local out = {}
        for k, x in pairs(v) do
            out[k] = deep(x)
        end
        return out
    end

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S207SDJSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            local v = store[s]
            if v == nil then
                return nil
            end
            return deep(v)
        end
    end)

    local function reload()
        local saved = onSave()
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
    end

    it("SD5a. the latches survive a save and load mid-activation", function()
        duel(NARTAK, SIRO)
        die(19)
        attack("x", "t")
        assert.are.equal(1, echo())
        reload()
        assert.are.equal(1, echo())
        Phases._prompt_action = function() end
        attack("x", "t")
        assert.are.equal(16 - 12, State.units.t.health, chat())
        assert.are.equal(1, echo(), "the echo half stays used after the reload")
    end)

    it("SD5b. control: with no latch set before the reload, the handler is back after it", function()
        duel(NARTAK, SIRO)
        reload()
        Phases._prompt_action = function() end
        die(19)
        attack("x", "t")
        assert.are.equal(1, echo(), "re-registered on load: " .. chat())
    end)
end)
