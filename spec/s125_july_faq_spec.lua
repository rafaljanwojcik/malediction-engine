-- S125 -- the July 2026 FAQ against the engine, the entries S121 / S123 did not
-- check (docs/reference/faq_july2026_engine_check.md). Authority: card text >
-- the official rulebook / FAQ > the owner's rulings ("FAQ is above my rulings",
-- owner 2026-11-15). Every unit is a REAL CARD_DB row.
--
--   CI   EFFIGY OF CHAOS (Chaotic Impulse): "Q: Can I play channel spells
--        through Chaotic Impulse even during my opponents' activation? A: Yes."
--        "Q: If a spell is revealed through Chaotic Impulse, do I still need to
--        spend echo to play it? A: Yes." "Q: If I have already played a channel
--        spell this activation, can I still play other channel spells through
--        Chaotic Impulse? A: Yes." "Q: If I play my first channel spell through
--        Chaotic Impulse, can I then play a channel spell from my hand? A: Yes."
--   DR   ANDRAVON: "Does that mean that the attack granted by Divine Retribution
--        against a unit with the Counterattack and/or Riposte abilities would
--        trigger that unit's respective ability? A: Yes." and "Divine
--        Retribution only triggers if damage was fully prevented." (not
--        absorbed by Protection, not reduced by Resistance).
--   OW   OVERWATCH: "... would performing its Overwatch attack provoke
--        retaliation from the engaged enemy? A: Yes."
--   FR   FRENZIED: "can I play Channels before charging? A: Yes."
--   SM   SINGLE MINDED: "... actions that are not attack or move (such as a
--        charge or a shift)? A: No."
--   FO   FEIGN OPENING: "Q: Can a unit forgo its retaliation from this
--        ability? A: No."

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
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, Dash, Nimble
local REVENANT = "Armored Revenant" -- Cleave, Counterattack, DEF 12, HP 12
local LANCER = "Warden's Lancer" -- Riposte, DEF 13, HP 10
local WATCHER = "Arcane Sentinel" -- Overwatch 2, RNG 10
local DEATHS_CALL = "Death's Call" -- channel, 5 echo, no target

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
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

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function spy_retaliations()
    local log = {}
    local real = Combat.resolve_retaliation
    Combat.resolve_retaliation = function(rid, tid, cb, kind, opts)
        table.insert(log, { rid = rid, tid = tid, kind = kind })
        return real(rid, tid, cb, kind, opts)
    end
    return log, function()
        Combat.resolve_retaliation = real
    end
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

-- ===========================================================================
describe("S125 CI -- Chaotic Impulse follows the July 2026 FAQ", function()
    ---player2 holds Effigy of Chaos; player2's unit `v` is defeated during the
    ---activation of `act_uid`. The deck's top card is Death's Call.
    local function defeat_v(act_uid)
        Legacies.register("player2", "Chaotic Impulse")
        State.players.player2.deck = { DEATHS_CALL, RAIDER }
        State.players.player2.echo = 20
        activate(act_uid)
        State.units.v.health = 0
        Combat.process_defeat("v", act_uid == "v" and nil or act_uid, function() end)
    end

    it("CI1. during the OPPONENT's activation a revealed channel is offered, played, and its echo PAID", function()
        card_unit("atk", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("v", "player2", { 0, 1, 6 }, RAIDER)
        card_unit("p2", "player2", { 8, 1, 8 }, RAIDER)
        defeat_v("atk")
        local d = State.pending_decision
        assert.are.equal("chaotic_impulse", d and d.type, chat())
        State.resolve_decision({ play = true })
        assert.are.equal(20 - 5, State.players.player2.echo, "echo still spent (FAQ): " .. chat())
        assert.are.equal(1, count(State.players.player2.discard, DEATHS_CALL), "the channel resolved")
        assert.are.equal(0, count(State.players.player2.deck, DEATHS_CALL))
        assert.are.equal(12 - 3, State.units.atk.health, "Death's Call dealt its 3")
        assert.is_nil(State.current_activation._extra_channel_for, "the one-cast grant is spent")
    end)

    it(
        "CI2. the grant is one cast: the seat still cannot play a channel from hand in the opponent's activation",
        function()
            card_unit("atk", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("v", "player2", { 0, 1, 6 }, RAIDER)
            card_unit("p2", "player2", { 8, 1, 8 }, RAIDER)
            defeat_v("atk")
            State.resolve_decision({ play = true })
            State.players.player2.hand = { DEATHS_CALL }
            local chk = Spells.can_play_spell("player2", DEATHS_CALL)
            assert.is_false(chk.valid)
            assert.are.equal("not your unit's activation", chk.reason)
        end
    )

    -- S126 (owner ruling 2026-11-15): an unplayed spell stays on top of the deck.
    it("CI3. a seat that cannot pay is not offered the play: the reveal stays on top, the reason printed", function()
        card_unit("atk", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("v", "player2", { 0, 1, 6 }, RAIDER)
        Legacies.register("player2", "Chaotic Impulse")
        State.players.player2.deck = { DEATHS_CALL, RAIDER }
        State.players.player2.echo = 2
        activate("atk")
        State.units.v.health = 0
        Combat.process_defeat("v", "atk", function() end)
        local d = State.pending_decision
        assert.is_false(d ~= nil and d.type == "chaotic_impulse", "no offer at 2 echo")
        assert.are.equal(0, count(State.players.player2.discard, DEATHS_CALL), "not discarded (owner ruling)")
        assert.are.equal(DEATHS_CALL, State.players.player2.deck[1], "it stays on top of the deck")
        assert.are.equal(2, State.players.player2.echo)
        assert.is_truthy(chat():find("insufficient echo", 1, true), chat())
    end)

    it("CI4. own activation, a channel ALREADY played: still offered; the hand channel stays playable after", function()
        card_unit("own", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("v", "player2", { 0, 1, 6 }, RAIDER)
        card_unit("e", "player1", { 8, 1, 8 }, RAIDER)
        Legacies.register("player2", "Chaotic Impulse")
        State.players.player2.deck = { DEATHS_CALL, RAIDER }
        State.players.player2.echo = 20
        activate("own")
        State.current_activation.channel_played = true
        State.units.v.health = 0
        Combat.process_defeat("v", nil, function() end)
        assert.are.equal("chaotic_impulse", State.pending_decision and State.pending_decision.type, chat())
        State.resolve_decision({ play = true })
        assert.are.equal(15, State.players.player2.echo, chat())
        assert.is_true(State.current_activation.channel_played, "the Impulse channel did not reset the limit")
    end)

    it(
        "CI5. own activation, the FIRST channel through Chaotic Impulse: a channel from hand is still playable",
        function()
            card_unit("own", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("v", "player2", { 0, 1, 6 }, RAIDER)
            card_unit("e", "player1", { 8, 1, 8 }, RAIDER)
            Legacies.register("player2", "Chaotic Impulse")
            State.players.player2.deck = { DEATHS_CALL, RAIDER }
            State.players.player2.echo = 20
            activate("own")
            State.units.v.health = 0
            Combat.process_defeat("v", nil, function() end)
            State.resolve_decision({ play = true })
            assert.are.equal(15, State.players.player2.echo, chat())
            assert.is_falsy(State.current_activation.channel_played, "an extra channel does not count (RB p14)")
            State.players.player2.hand = { DEATHS_CALL }
            assert.is_true(Spells.can_play_spell("player2", DEATHS_CALL).valid)
        end
    )
end)

-- ===========================================================================
describe("S125 DR -- Divine Retribution's attack and its trigger", function()
    local function dr(target_card, target_health)
        Legacies.register("player2", "Divine Retribution")
        card_unit("dr", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player1", { 1.6, 1, 0 }, target_card, target_health)
        State._decision_auto_resolver = function(entry)
            if entry.type == "divine_retribution" then
                return { attack = true }
            end
            return {}
        end
    end

    local function prevented(extra)
        local ev = { target_id = "dr", original_amount = 4, source = "attack", source_unit_id = "en" }
        for k, v in pairs(extra or {}) do
            ev[k] = v
        end
        Events.fire("on_damage_prevented", ev)
    end

    it("DR1. a HIT on a Counterattack unit: it retaliates against the Divine Retribution ally", function()
        dr(REVENANT)
        local log, undo = spy_retaliations()
        die(15) -- 15 + 2 = 17 vs DEF 12: a hit, POW 4
        prevented()
        undo()
        assert.are.equal(12 - 4, State.units.en.health, "the free attack hit")
        assert.are.equal(1, #log, chat())
        assert.are.equal("en", log[1].rid)
        assert.are.equal("dr", log[1].tid)
        assert.are.equal(12 - 4, State.units.dr.health, "the Counterattack landed: 15 + 2 vs 12")
    end)

    it("DR2. a GRAZE on a Riposte unit: it retaliates", function()
        dr(LANCER)
        local log, undo = spy_retaliations()
        die(5) -- 5 + 2 = 7 vs DEF 13: a graze, POW 2
        prevented()
        undo()
        assert.are.equal(10 - 2, State.units.en.health)
        assert.are.equal(1, #log, chat())
        assert.are.equal("en", log[1].rid)
    end)

    it("DR3. a Counterattack unit DEFEATED by the hit does not retaliate (FAQ COUNTERATTACK)", function()
        dr(REVENANT, 3)
        local log, undo = spy_retaliations()
        die(15)
        prevented()
        undo()
        assert.is_nil(State.units.en)
        assert.are.equal(0, #log)
    end)

    it("DR4. a GRAZE on a Counterattack unit (no Riposte): no retaliation", function()
        dr(REVENANT)
        local log, undo = spy_retaliations()
        die(5)
        prevented()
        undo()
        assert.are.equal(12 - 2, State.units.en.health)
        assert.are.equal(0, #log)
    end)

    it("DR5. damage ABSORBED (Protection) or REDUCED (Resistance) to 0 does not trigger it", function()
        dr(REVENANT)
        die(15)
        prevented({ absorbed = true })
        assert.are.equal(12, State.units.en.health, "absorbed: no attack")
        prevented({ reduced = true })
        assert.are.equal(12, State.units.en.health, "reduced: no attack")
        prevented()
        assert.are.equal(12 - 4, State.units.en.health, "control: a full prevention still triggers")
    end)

    it("DR6. the pipeline marks a Resistance reduction to 0, and Divine Retribution stays silent", function()
        Legacies.register("player2", "Divine Retribution")
        card_unit("dr", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player1", { 1.6, 1, 0 }, REVENANT)
        table.insert(State.units.dr.skills, { name = "Resistance", level = 2 })
        EffectRegistry.register_unit_skills("dr")
        local seen
        Events.on("on_damage_prevented", function(d)
            seen = d
        end, { source_id = "s125_spy", priority = 1 })
        Combat.apply_damage("dr", 2, { source = "attack", source_unit_id = "en" }, function() end)
        assert.is_truthy(seen, "the reduction to 0 still fires on_damage_prevented")
        assert.is_true(seen.reduced == true)
        assert.are_not.equal("divine_retribution", State.pending_decision and State.pending_decision.type)
    end)
end)

describe("S125 DR7 -- a real Protection absorb is marked absorbed", function()
    it(
        "DR7. Knight of Astaris absorbs all 3 for Rogarth: on_damage_prevented carries absorbed, no Retribution",
        function()
            Legacies.register("player1", "Divine Retribution")
            card_unit("KN", "player1", { 0, 1, 0 }, "Knight of Astaris")
            card_unit("RG", "player1", { 1.5, 1, 0 }, "Rogarth, the Breaker")
            card_unit("EN", "player2", { 2.6, 1, 0 }, "Truestone Exemplar")
            local seen, dr_offers = nil, 0
            Events.on("on_damage_prevented", function(d)
                seen = d
            end, { source_id = "s125_spy", priority = 1 })
            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    return { absorb = true }
                end
                if d.type == "divine_retribution" then
                    dr_offers = dr_offers + 1
                end
                return nil
            end
            Combat.apply_damage("RG", 3, { source = "attack", source_unit_id = "EN" }, function() end)
            assert.is_truthy(seen, "the absorb took the damage to 0: " .. chat())
            assert.is_true(seen.absorbed == true)
            assert.are.equal(0, dr_offers)
        end
    )
end)

-- ===========================================================================
describe("S125 OW -- an engaged holder's ranged Overwatch shot provokes", function()
    local saved_resume
    before_each(function()
        saved_resume = Phases._resume_after_move
        Phases._resume_after_move = function() end
    end)
    after_each(function()
        Phases._resume_after_move = saved_resume
    end)

    it("OW1. the engaged enemy's free hit rolls before the shot at the mover", function()
        card_unit("w", "player1", { 0, 1, 0 }, WATCHER)
        card_unit("eng", "player2", { 1.6, 1, 0 }, RAIDER) -- engaged with the holder
        card_unit("mv", "player2", { 0, 1, 6 }, RAIDER) -- within RNG 10, not nearby
        Engagement.update()
        assert.is_truthy(Engagement.is_engaged("w"), "fixture: engaged")
        local log, undo = spy_retaliations()
        die(15)
        Events.fire("on_move_resolved", { unit_id = "mv", destination = State.units.mv.position })
        assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type, chat())
        State.resolve_decision({ overwatch = true })
        undo()
        assert.are.equal(1, #log, chat())
        assert.are.equal("eng", log[1].rid)
        assert.are.equal("w", log[1].tid)
        assert.are.equal("free_hit", log[1].kind)
        assert.is_true(State.units.mv.health < 12, "then the Overwatch shot")
    end)

    it("OW2. control: an unengaged holder's ranged shot provokes nothing", function()
        card_unit("w", "player1", { 0, 1, 0 }, WATCHER)
        card_unit("mv", "player2", { 0, 1, 6 }, RAIDER)
        local log, undo = spy_retaliations()
        die(15)
        Events.fire("on_move_resolved", { unit_id = "mv", destination = State.units.mv.position })
        State.resolve_decision({ overwatch = true })
        undo()
        assert.are.equal(0, #log)
        assert.is_true(State.units.mv.health < 12)
    end)
end)

-- ===========================================================================
describe("S125 FR / SM -- the activation gates", function()
    it("FR1. a Frenzied unit that must charge may still play a spell first; a move stays refused", function()
        card_unit("fz", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 8 }, RAIDER)
        activate("fz")
        local real = Actions.frenzied_charge_required
        Actions.frenzied_charge_required = function()
            return true
        end
        local spell_reason = Phases.action_gate_refusal("fz", "spell")
        local move_reason, move_kind = Phases.action_gate_refusal("fz", "move")
        Actions.frenzied_charge_required = real
        assert.is_nil(spell_reason)
        assert.are.equal("frenzied", move_kind, tostring(move_reason))
    end)

    it("SM1. Single Minded refuses a charge outright; move and attack still pass", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        activate("sm")
        State.current_activation.single_minded = true
        local _, charge_kind = Phases.action_gate_refusal("sm", "charge")
        assert.are.equal("sm_forbidden", charge_kind)
        assert.is_nil((Phases.action_gate_refusal("sm", "move")))
        assert.is_nil((Phases.action_gate_refusal("sm", "attack")))
    end)
end)

-- ===========================================================================
describe("S125 FO -- Feign Opening's retaliation cannot be forgone", function()
    it("FO1. no retaliation_offer: the swing goes straight to its die", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER)
        local raised = {}
        State._on_pending_decision = function(d)
            table.insert(raised, d.type)
        end
        local done = false
        Combat.resolve_retaliation("b", "a", function()
            done = true
        end, "retaliation", { no_forfeit = true })
        assert.are.equal("die_roll", raised[1], table.concat(raised, ","))
        for _, t in ipairs(raised) do
            assert.are_not.equal("retaliation_offer", t)
        end
        State.resolve_decision(12)
        assert.is_true(done)
    end)

    it("FO2. control: an ordinary retaliation is offered first", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER)
        Combat.resolve_retaliation("b", "a", function() end, "retaliation")
        assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
    end)

    it("FO3. Champion of Drav's Feign Opening: the chosen enemy is never offered the forfeit", function()
        card_unit("ch", "player1", { 0, 1, 0 }, "Champion of Drav")
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        activate("ch")
        APSkills.use_skill("ch", "Feign Opening", { "en" }, function() end)
        local d = State.pending_decision
        assert.is_truthy(d, chat())
        assert.are_not.equal("retaliation_offer", d.type)
        assert.are.equal("die_roll", d.type)
    end)
end)

-- ===========================================================================
describe("S125 CA -- Call to Arms does not equip an engaged unit", function()
    local ITEM = "Amulet of Vigor"

    it("CA1. the scripted door: an engaged ally does not get the item; it goes to hand", function()
        assert.are.equal("attachment", CARD_DB[ITEM].card_type, "fixture drift")
        card_unit("al", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_truthy(Engagement.is_engaged("al"), "fixture: engaged")
        State.players.player1.deck = { ITEM }
        State.players.player1.hand = {}
        Spells._resolvers["call_to_arms"]({}, { "play", "al" }, "player1")
        assert.are.equal(0, count(State.units.al.attachments, ITEM))
        assert.are.equal(1, count(State.players.player1.hand, ITEM), chat())
    end)

    it("CA2. control: an unengaged ally is equipped", function()
        card_unit("al", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 0, 1, 9 }, RAIDER)
        Engagement.update()
        State.players.player1.deck = { ITEM }
        State.players.player1.hand = {}
        Spells._resolvers["call_to_arms"]({}, { "play", "al" }, "player1")
        assert.are.equal(1, count(State.units.al.attachments, ITEM), chat())
    end)
end)
