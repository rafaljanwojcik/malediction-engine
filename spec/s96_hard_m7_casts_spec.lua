-- S96 (Stage 3 milestone 7, M7-G2 / M7-L2): the Hard cast override.
--
-- Four cards Bot.spell_exclusion rules out are cast by a HARD seat on a plan
-- (Bot._M7.CAST_PLANS) that prices them positive; the plan is the liveness
-- gate and carries its slot picks to the engine's own slot prompts. Normal and
-- Easy keep the exclusion. Every unit, relic and spell is a REAL CARD_DB row.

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

local RAIDER = "Boneclaw Raider" -- unit, elite, 6 echo, 12 HP, melee 4/2, SPD 6
local BOAR = "Cursehost Boar" -- unit, basic, 2 echo, 6 HP
local UNCAGED = "Uncaged Experiment" -- unit, basic, 3 echo, 8 HP
local RELIC = "Boots of Celerity" -- a real relic

local said
local saved = {}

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
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

---Activate a player2 (bot) unit the way the engine does.
local function activate(uid)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function castable_names(pk, uid)
    local out = {}
    for _, s in ipairs(Bot.castable_spells(pk, uid)) do
        out[s.card_name] = s
    end
    return out
end

local function off(key)
    Bot.HARD.OFF[key] = true
    finally(function()
        Bot.HARD.OFF[key] = nil
    end)
end

---Tick the bot until `pred` holds (or n ticks).
local function tick_until(pred, n)
    for _ = 1, n or 40 do
        if pred() then
            return true
        end
        Bot._cooldown = 0
        Bot.tick()
    end
    return pred()
end

local function in_discard(pk, name)
    for _, c in ipairs(State.players[pk].discard or {}) do
        if c == name then
            return true
        end
    end
    return false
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
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player2.echo = 20
    State.players.player1.mastery = 15
    State.players.player2.mastery = 0
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot._levels = {}
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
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
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
describe("S96 M7-G2 -- Pact of Demise: a Hard trade for an enemy carrier", function()
    local function board()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("pawn", "player2", { 0, 1, 0 }, BOAR)
        card_unit("carrier", "player1", { 1.6, 1, 0 }, UNCAGED)
        table.insert(State.units.carrier.attachments, RELIC)
        assert.are.equal("relic", CARD_DB[RELIC].card_type, "fixture: a real relic")
        State.players.player2.hand = { "Pact of Demise" }
    end

    it("P1. Normal never casts it; Hard casts it on the Boar + the carrier", function()
        board()
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Pact of Demise"], "Normal: excluded")
        Bot.set_level("player2", "hard")
        local s = castable_names("player2", "me")["Pact of Demise"]
        assert.is_not_nil(s)
        assert.are.same({ "pawn", "carrier" }, s.seeker_plan.picks)
        off("seeker_spells")
        assert.is_nil(castable_names("player2", "me")["Pact of Demise"], "OFF.seeker_spells")
    end)

    it("P2. the whole cast through the seat's door: both units defeated, card discarded", function()
        board()
        Bot.set_level("player2", "hard")
        activate("me")
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return in_discard("player2", "Pact of Demise")
        end))
        tick_until(function()
            return State.units.carrier == nil or (State.units.carrier.health or 1) <= 0
        end)
        local c, p = State.units.carrier, State.units.pawn
        assert.is_true(c == nil or c.health <= 0 or c.defeated == true, "the carrier died")
        assert.is_true(p == nil or p.health <= 0 or p.defeated == true, "the pawn paid")
    end)

    it("P2b. no trade on an enemy of a HIGHER rank (a basic Boar cannot pact an elite carrier)", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("pawn", "player2", { 0, 1, 0 }, BOAR)
        card_unit("carrier", "player1", { 1.6, 1, 0 }, RAIDER)
        table.insert(State.units.carrier.attachments, RELIC)
        State.players.player2.hand = { "Pact of Demise" }
        Bot.set_level("player2", "hard")
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Pact of Demise"])
    end)

    it("P4. never a Seeker as the sacrifice, even when the trade's value clears PACT_MIN", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("kar", "player2", { 0, 1, 0 }, "Kar-Mamok")
        card_unit("carrier", "player1", { 2.2, 1, 0 }, RAIDER)
        table.insert(State.units.carrier.attachments, RELIC)
        assert.are.equal("seeker", CARD_DB["Kar-Mamok"].card_type, "fixture: a real Seeker")
        State.players.player2.hand = { "Pact of Demise" }
        Bot.set_level("player2", "hard")
        activate("me")
        assert.are.same({ "carrier" }, Engagement.get_engaged_enemies("kar"), "fixture: the pair is engaged")
        assert.is_true(
            Config.RANK_ORDER[CARD_DB[RAIDER].rank] <= Config.RANK_ORDER[CARD_DB["Kar-Mamok"].rank],
            "fixture: the rank gate passes (elite <= legendary)"
        )
        local v = Bot.kill_value("carrier", "player2") - Bot.kill_value("kar", "player1")
        assert.is_true(v >= Bot.HARD.PACT_MIN, "fixture: the value bar passes (" .. tostring(v) .. ")")
        assert.is_nil(Bot._M7.CAST_PLANS["Pact of Demise"]("player2"), "only the Seeker exclusion stops it")
        assert.is_nil(castable_names("player2", "me")["Pact of Demise"])
    end)

    it("P5. an enemy engaged by the ally is never a claimant, so the Pact has no claim-deny term", function()
        -- Why the first cut's `+ CLAIM_DENY_VALUE for a claimant` term was
        -- removed (S96 review F1): Endgame.can_claim_relic refuses an
        -- engaged unit (step 4), and a Pact enemy is engaged by definition.
        local H = Bot._H
        card_unit("e", "player1", { 10, 1, 0 }, UNCAGED) -- no Clumsy (the Boar has it)
        State.husks.hc = { guid = "g_hc", position = { 11.4, 1, 0 }, active = true }
        Engagement.update()
        assert.are.equal("hc", H.claimant("e"), "fixture: unengaged at the husk, it claims")
        card_unit("pawn", "player2", { 8.4, 1, 0 }, BOAR)
        Engagement.update()
        assert.are.same({ "e" }, Engagement.get_engaged_enemies("pawn"), "fixture: a Pact pair")
        assert.are.equal("unit is engaged", Endgame.can_claim_relic("e", "hc").reason)
        assert.is_nil(H.claimant("e"))
    end)

    it("P3. no trade when the ally is worth more than the enemy (a Raider for a Boar)", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("knight", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("boar", "player1", { 1.6, 1, 0 }, BOAR)
        State.players.player2.hand = { "Pact of Demise" }
        Bot.set_level("player2", "hard")
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Pact of Demise"])
    end)
end)

-- =========================================================================
describe("S96 M7-L2 -- Trial of Stone: an extra melee attack for Hard (REJECTED: off by default)", function()
    -- S102 AMENDMENT: these examples pin the S96 plan (the SEEKER_SPELLS
    -- switch). S102's key "trial_of_stone" (a tightened plan, Normal and
    -- Hard) takes precedence while on, so the block runs with it OFF -- the
    -- S96 behaviour byte for byte. The new plan: spec/s102_bot_cards_spec.lua.
    before_each(function()
        Bot.HARD.SEEKER_SPELLS["Trial of Stone"] = true
        Bot.TUNE_OFF = { player2 = { trial_of_stone = true } }
    end)
    after_each(function()
        Bot.HARD.SEEKER_SPELLS["Trial of Stone"] = false
        Bot.TUNE_OFF = {}
    end)

    it("T0. with the switch off it is never cast, and is spare again", function()
        Bot.HARD.SEEKER_SPELLS["Trial of Stone"] = false
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("ally", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, UNCAGED, 3)
        State.players.player2.hand = { "Trial of Stone" }
        Bot.set_level("player2", "hard")
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Trial of Stone"])
        assert.is_true(Bot.dead_for("player2", "Trial of Stone"), "spare again for the bid / discard")
    end)

    it("T1. Normal never casts it; Hard casts it on a killable engaged enemy; the kill lands, no swing back", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("ally", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, UNCAGED, 3)
        State.players.player2.hand = { "Trial of Stone" }
        -- S102 fix round AMENDMENT: an own deck to pay the kill's draw. With
        -- the empty deck this example used to cast into an immediate deck-out
        -- loss (Phases._draw_card); key "deck_out" now refuses that cast.
        State.players.player2.deck = { BOAR, BOAR }
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Trial of Stone"], "Normal: excluded")
        Bot.set_level("player2", "hard")
        local s = castable_names("player2", "me")["Trial of Stone"]
        assert.is_not_nil(s)
        assert.are.same({ "ally", "foe" }, s.seeker_plan.picks)
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return in_discard("player2", "Trial of Stone")
        end))
        local f = State.units.foe
        assert.is_true(f == nil or f.health <= 0, "the planned attack killed the Experiment")
        -- SEQUENTIAL (owner ruling S96): the killed defender never swings back.
        assert.are.equal(12, State.units.ally.health, "a defeated defender does not hit back")
    end)

    it("T2b. no Trial when the ally cannot kill and the swing back would likely kill it", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("ally", "player2", { 0, 1, 0 }, RAIDER, 2)
        card_unit("foe", "player1", { 1.6, 1, 0 }, UNCAGED)
        State.players.player2.hand = { "Trial of Stone" }
        Bot.set_level("player2", "hard")
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Trial of Stone"])
    end)

    it("T2. no Trial when nothing is in an own unit's melee reach", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("ally", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 10, 1, 10 }, BOAR, 3)
        State.players.player2.hand = { "Trial of Stone" }
        Bot.set_level("player2", "hard")
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Trial of Stone"])
    end)

    it("T3. Spell Strike (the analysis's question): it lights for a NON-active ally once a spell is played", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("ally", "player2", { 0, 1, 0 }, RAIDER)
        table.insert(State.units.ally.skills, { name = "Spell Strike", level = 1 })
        EffectRegistry.register_unit_skills("ally")
        activate("me")
        local before = Combat.effective_stat("ally", "pow_mod")
        Spells.mark_spell_played("player2")
        local after = Combat.effective_stat("ally", "pow_mod")
        assert.are.equal((before or 0) + 1, after)
    end)
end)

-- =========================================================================
describe("S96 M7-G2 -- Dilemma of Fate and Somber Surrender plans", function()
    it("D1. Dilemma: Hard casts it for a unit missing 6+, never for a scratch; Normal never", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER, 5)
        card_unit("foe", "player1", { 10, 1, 10 }, BOAR)
        State.players.player2.hand = { "Dilemma of Fate" }
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Dilemma of Fate"])
        Bot.set_level("player2", "hard")
        assert.is_not_nil(castable_names("player2", "me")["Dilemma of Fate"])
        State.units.me.health = 10
        Bot._tried = nil
        assert.is_nil(castable_names("player2", "me")["Dilemma of Fate"], "2 missing: not worth 3 echo")
    end)

    it(
        "D3. Dilemma: a relic carrier missing only 3 (the VIP bar) is worth it; the same unit without the relic is not",
        function()
            card_unit("me", "player2", { -12, 1, -12 }, RAIDER, 9)
            card_unit("foe", "player1", { 10, 1, 10 }, BOAR)
            table.insert(State.units.me.attachments, RELIC)
            State.players.player2.hand = { "Dilemma of Fate" }
            assert.is_true(
                3 >= Bot.HARD.DILEMMA_MISSING_VIP and 3 < Bot.HARD.DILEMMA_MISSING,
                "fixture: between the bars"
            )
            Bot.set_level("player2", "hard")
            activate("me")
            assert.is_not_nil(castable_names("player2", "me")["Dilemma of Fate"], "a carrier: the VIP bar")
            State.units.me.attachments = {}
            Bot._tried = nil
            assert.is_nil(castable_names("player2", "me")["Dilemma of Fate"], "no relic: the 6 bar")
        end
    )

    it("D2. Dilemma end to end: the Normal opponent names the mode (heal), the caster heals its hurt unit", function()
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER, 3)
        card_unit("foe", "player1", { 10, 1, 10 }, BOAR)
        State.players.player2.hand = { "Dilemma of Fate" }
        State.bot_players = { player1 = true, player2 = true }
        Bot.set_level("player2", "hard")
        activate("me")
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return in_discard("player2", "Dilemma of Fate")
        end, 60))
        assert.are.equal(11, State.units.me.health, "8 health recovered")
    end)

    it("S1. Somber Surrender: a cheap unengaged donor heals the hurt Raider; amount keeps the donor alive", function()
        -- S109 (amended): the plan_gaps value checks (a Duplicate copy worth its
        -- echo, a Somber heal that changes this round's fight) are off: this
        -- board pins the older plan's rule.
        Bot.TUNE_OFF.player2 = { plan_gaps = true }
        finally(function()
            Bot.TUNE_OFF = {}
        end)
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER, 4)
        card_unit("donor", "player2", { -6, 1, -12 }, BOAR)
        card_unit("foe", "player1", { 10, 1, 10 }, BOAR)
        State.players.player2.hand = { "Somber Surrender" }
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Somber Surrender"], "Normal: excluded")
        Bot.set_level("player2", "hard")
        local s = castable_names("player2", "me")["Somber Surrender"]
        assert.is_not_nil(s)
        assert.are.same({ "donor", "me" }, s.seeker_plan.picks)
        assert.are.equal(4, s.seeker_plan.amount, "6 HP less the 2 margin")
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return in_discard("player2", "Somber Surrender")
        end))
        assert.are.equal(8, State.units.me.health)
        assert.are.equal(2, State.units.donor.health)
    end)

    it("S4. never an ENGAGED donor (it would be drained into a kill range); unengaged it is the donor", function()
        -- S109 (amended): the plan_gaps value checks (a Duplicate copy worth its
        -- echo, a Somber heal that changes this round's fight) are off: this
        -- board pins the older plan's rule.
        Bot.TUNE_OFF.player2 = { plan_gaps = true }
        finally(function()
            Bot.TUNE_OFF = {}
        end)
        card_unit("me", "player2", { -12, 1, -12 }, RAIDER, 4)
        card_unit("donor", "player2", { -6, 1, -12 }, BOAR)
        card_unit("foe", "player1", { -4.4, 1, -12 }, BOAR)
        State.players.player2.hand = { "Somber Surrender" }
        Bot.set_level("player2", "hard")
        activate("me")
        assert.is_true(Engagement.is_engaged("donor"), "fixture: the donor is engaged")
        assert.is_false(Engagement.is_engaged("me"), "fixture: the recipient is not")
        assert.is_nil(Bot._M7.CAST_PLANS["Somber Surrender"]("player2"))
        assert.is_nil(castable_names("player2", "me")["Somber Surrender"])
        State.units.foe.position = { 10, 1, 10 }
        Engagement.update()
        Bot._tried = nil
        local s = castable_names("player2", "me")["Somber Surrender"]
        assert.is_not_nil(s, "control: the same donor, unengaged")
        assert.are.same({ "donor", "me" }, s.seeker_plan.picks)
    end)

    it("S2. never the more valuable unit as the donor", function()
        card_unit("me", "player2", { -12, 1, -12 }, BOAR, 2)
        card_unit("rich", "player2", { -6, 1, -12 }, RAIDER)
        card_unit("foe", "player1", { 10, 1, 10 }, BOAR)
        State.players.player2.hand = { "Somber Surrender" }
        Bot.set_level("player2", "hard")
        activate("me")
        assert.is_nil(castable_names("player2", "me")["Somber Surrender"])
    end)

    it("S3. the spare predicate: an overridden card is live for Hard, spare with OFF.seeker_spells", function()
        Bot.set_level("player2", "hard")
        assert.is_false(Bot.dead_for("player2", "Pact of Demise"))
        assert.is_true(Bot.dead_for("player2", "Rippling Potential"), "no plan: still dead")
        off("seeker_spells")
        assert.is_true(Bot.dead_for("player2", "Pact of Demise"))
    end)
end)
