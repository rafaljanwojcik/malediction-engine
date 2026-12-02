-- S74 fixer FS: the register S-21 review (revS) findings, fixed.
--
--   * G1-G10: the reviewer's gap probes, lifted as asserting examples (G6
--     FLIPPED by the MINOR-1 bot ruling -- a bot now sacrifices when echo
--     could not cover the spell AND the unit, so the filter offers it).
--   * FX1 (MAJOR-1, ruling "cost modifiers stack"): the Liastrum Transmuter
--     prices its cast as max(0, Spells.get_echo_cost - 2), so Spell Focus and
--     Arcane apply underneath; the nested free cast spends the Focus.
--   * FX2 / FX3 (MINOR-1): a Dimension Breach / Answer the Call cast whose
--     echo cannot cover the unit by ANY payment (echo < reserve) is refused by
--     Spells.pay_cast_cost up front, nothing spent; the bot branch prices the
--     reserve too.
--   * MINOR-2: the seat's own "Cancel cast" reports reason "cancelled" and the
--     channel door prints "<card>: cast cancelled", not "Spell failed".
--   * Consume Carcass mirrors its banish physically (the Runefold mirror).
--
-- Every example names the mutation it catches.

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
require("test_harness")
require("main")
require("flow")

local PRISTINE_EVENTS = Events.snapshot()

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
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
end)

after_each(function()
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

-- =========================================================================
-- Fixtures: real CARD_DB rows
-- =========================================================================

local GRIZA = "Griza, Lingering Wound" -- 14 HP seeker: Soul Sacrifice
local FOCUS = "Liastrum Accumulator" -- unit, echo 3: Spell Focus 1 (+ Catalyst)
local OTHER = "Boneclaw Raider" -- unit, echo 6: no cost skill
local CHEAP = "Liastrum Accumulator" -- the unit Dimension Breach deploys (echo 3)

local function card_unit(id, owner, pos, opts)
    opts = opts or {}
    local card_name = opts.card_name or OTHER
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    -- An attachment's printed skills (e.g. Seal of the Nexi), read off its row.
    if opts.attachment then
        for _, s in ipairs(CARD_DB[opts.attachment].skills or {}) do
            table.insert(skills, { name = s.name, level = s.level })
        end
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = opts.health,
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
    Actions.begin_activation(uid)
end

local function db_filter(pk, name)
    local slot = Spells.DEFINITIONS["Dimension Breach"].target_slots[1]
    return slot.card_filter(CARD_DB[name], name, {}, {}, pk)
end

local function in_hand(pk, name)
    for _, c in ipairs(State.players[pk].hand) do
        if c == name then
            return true
        end
    end
    return false
end

local function deployed(pk, name)
    for _, u in pairs(State.units) do
        if u.card_name == name and u.owner == pk then
            return true
        end
    end
    return false
end

local function focus_on(uid)
    APSkills.use_skill(uid, "Spell Focus", {}, function() end)
    assert.is_true(State.current_activation.spell_focus_active == true, "fixture: Spell Focus did not fire")
end

local function prints()
    local out = {}
    _G.printToAll = function(msg)
        table.insert(out, tostring(msg))
    end
    return out
end

local function any_has(list, needle)
    for _, m in ipairs(list) do
        if string.find(m, needle, 1, true) then
            return true
        end
    end
    return false
end

-- =========================================================================
-- G1-G10: the reviewer's gap probes (revS), asserting
-- =========================================================================

describe("S74 FS: the revS gap probes", function()
    it("G1. reserve is the unit's FULL cost: echo 6, DB 4 + unit 3 -> No cancels, context.echo 3", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 6
        Engagement.update()
        activate("griza")
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, CHEAP)
        local got = {}
        Spells.play_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        -- catches V08 / V09 (reserve off by one) and V14 / V15 (the context)
        assert.are.equal(3, State.pending_decision.context.echo)
        assert.are.equal(3, State.pending_decision.context.echo_reserved)
        State.resolve_decision({ sacrifice = false })
        assert.is_false(got[1] and got[1].valid == true)
        -- MINOR-2: the seat's own choice, not a shortfall
        assert.are.equal("cancelled", got[1] and got[1].reason)
        assert.are.equal(6, State.players.player1.echo)
        assert.is_true(in_hand("player1", "Dimension Breach"))
    end)

    it("G2. Blue's REACTIVE swift during Red's Focus activation leaves Red's Focus standing, Blue pays full", function()
        card_unit("foc", "player1", { 0, 1, 0 }, { card_name = FOCUS })
        card_unit("v", "player2", { 10, 1, -10 }, { health = 4 })
        card_unit("friend", "player2", { 10, 1, -7 }, { health = 5 })
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        Engagement.update()
        activate("foc")
        focus_on("foc")
        table.insert(State.players.player2.hand, "Price of Devotion")
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        assert.is_nil(State.units.friend, "fixture: the swift resolved")
        assert.are.equal(8, State.players.player2.echo, "Blue paid the printed 2")
        -- catches V22 (the reactive consume reading the active seat)
        assert.is_true(State.current_activation.spell_focus_active == true, "Red's Focus stands")
    end)

    it("G3. a REACTIVE swift refused at payment (soul_sacrifice No, echo 0) leaves the Focus standing", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA, attachment = "Seal of the Nexi" })
        card_unit("v", "player1", { 10, 1, -10 }, { health = 4 })
        card_unit("friend", "player1", { 10, 1, -7 }, { health = 5 })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 0
        State.players.player2.echo = 20
        Engagement.update()
        activate("griza")
        focus_on("griza")
        table.insert(State.players.player1.hand, "Price of Devotion")
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(1, State.pending_decision.context.cost, "priced with the Focus")
        State.resolve_decision({ sacrifice = false })
        assert.are.equal(14, State.units.griza.health)
        -- catches V23 (the reactive consume moved before the payment)
        assert.is_true(State.current_activation.spell_focus_active == true, "refused at payment: Focus stands")
    end)

    it("G4. the DB filter prices the spell WITH Spell Focus (echo 6 = 3 + 3)", function()
        card_unit("foc", "player1", { 0, 1, 0 }, { card_name = FOCUS })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 6
        Engagement.update()
        activate("foc")
        focus_on("foc")
        -- catches V05 (the filter pricing the spell at its printed cost)
        assert.is_true(db_filter("player1", CHEAP))
        State.players.player1.echo = 5
        assert.is_false(db_filter("player1", CHEAP))
    end)

    it("G5. the echo-only branch's boundary: echo 7 = 4 + 3 offers, 6 does not (no bearer)", function()
        card_unit("r1", "player1", { 0, 1, 0 })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 7
        Engagement.update()
        activate("r1")
        -- catches V01 (>= -> >)
        assert.is_true(db_filter("player1", CHEAP))
        State.players.player1.echo = 6
        assert.is_false(db_filter("player1", CHEAP))
    end)

    it("G6 (FLIPPED by MINOR-1). a BOT at echo == the spell's cost (4) sacrifices, so the unit IS offered", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 4
        Engagement.update()
        activate("griza")
        State.bot_players = { player1 = true }
        -- 4 - 4 = 0 < 3, and 4 >= 3: the bot pays the spell with health and
        -- keeps the echo for the unit -- the same answer as a human seat.
        -- catches: the filter's old bot exclusion ("a bot pays echo whenever it can")
        assert.is_true(db_filter("player1", CHEAP))
        State.players.player1.echo = 2
        assert.is_false(db_filter("player1", CHEAP), "the unit's own echo is never sacrificed")
    end)

    it("G7. a human at echo == the unit's cost (3) with the sacrifice IS offered", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 3
        Engagement.update()
        activate("griza")
        -- catches V02 (echo < unit_cost -> <=)
        assert.is_true(db_filter("player1", CHEAP))
    end)

    it("G8. Answer the Call's filter prices ITS OWN cost: echo 5 = 2 + 3 offers (no bearer)", function()
        card_unit("r1", "player1", { 0, 1, 0 })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 5
        Engagement.update()
        activate("r1")
        local slot = Spells.DEFINITIONS["Answer the Call"].target_slots[1]
        -- catches V28 (the AtC filter asking Dimension Breach's price)
        assert.is_true(slot.card_filter(CARD_DB[CHEAP], CHEAP, {}, {}, "player1"))
        State.players.player1.echo = 4
        assert.is_false(slot.card_filter(CARD_DB[CHEAP], CHEAP, {}, {}, "player1"))
    end)

    it("G9. the reserve is 0 for a non-unit name: Spells.DEFINITIONS echo_reserve", function()
        local r = Spells.DEFINITIONS["Dimension Breach"].echo_reserve
        -- catches V10 (the fallback 0 -> 3)
        assert.are.equal(0, r({ "Dimension Breach", { 5, 1, 5 } }))
        assert.are.equal(0, r({}))
        assert.are.equal(3, r({ CHEAP, { 5, 1, 5 } }))
        assert.are.equal(0, Spells.DEFINITIONS["Answer the Call"].echo_reserve({ "No Such Card" }))
    end)

    it("G10. Spell Focus never prices below 0 (a def cost 0)", function()
        -- S78: was Liastrum Decimation's S34 stub (cost 0); the real def
        -- prices at X >= 1, so a 0-cost fixture def keeps the floor in reach.
        local ZERO = "S78 Zero-Cost Fixture"
        Spells.DEFINITIONS[ZERO] = { spell_type = "channel", echo_cost = 0, effect = "unimplemented" }
        finally(function()
            Spells.DEFINITIONS[ZERO] = nil
        end)
        card_unit("foc", "player1", { 0, 1, 0 }, { card_name = FOCUS })
        card_unit("p2u", "player2", { -20, 1, -20 })
        Engagement.update()
        activate("foc")
        APSkills.use_skill("foc", "Spell Focus", {}, function() end)
        assert.is_true(State.current_activation.spell_focus_active == true)
        -- catches V20 (the Focus discount unfloored)
        assert.are.equal(0, Spells.get_echo_cost("player1", ZERO))
    end)
end)

-- =========================================================================
-- FX1 (MAJOR-1): Liastrum Transmuter + Spell Focus -- cost modifiers stack
-- =========================================================================

describe("S74 FS: Liastrum Transmuter prices through Spells.get_echo_cost", function()
    local function transmuter_board(echo, with_focus)
        card_unit("foc", "player1", { 0, 1, 0 }, { card_name = FOCUS })
        card_unit("e1", "player2", { -20, 1, -20 })
        State.players.player1.echo = echo
        State.players.player2.echo = 10
        Engagement.update()
        activate("foc")
        if with_focus then
            focus_on("foc")
        end
        Legacies._register_liastrum_transmuter("player1")
        table.insert(State.players.player1.hand, "Enforce Balance")
        -- S126: July 2026 FAQ p5 errata ENFORCE BALANCE ("it may only be used on an
        -- opponent who has more cards in hand than you") -- the fixture opponent
        -- holds more cards, so the card stays a legal cast.
        State.players.player2.hand = { "Twin Flames", "Twin Flames", "Twin Flames", "Twin Flames" }
        Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
    end

    it(
        "FX1 (FLIPPED). Enforce Balance 3 - Focus 1 - Transmuter 2 = 0 charged; the nested cast spends the Focus",
        function()
            transmuter_board(10, true)
            assert.are.equal("liastrum_transmuter", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ card_name = "Enforce Balance" })
            assert.is_false(in_hand("player1", "Enforce Balance"), "fixture: the cast went through")
            -- catches: the Transmuter pricing off the printed cost (the MAJOR-1 defect: 9)
            assert.are.equal(10, State.players.player1.echo)
            -- the ONE spell that used the Focus spent it
            assert.is_false(State.current_activation.spell_focus_active == true)
        end
    )

    it("FX1b. the picker uses the SAME price: echo 0 offers Enforce Balance only with the Focus", function()
        transmuter_board(0, true)
        -- catches: find_playable still on the printed cost (3 - 2 = 1 > 0: no prompt)
        local d = State.pending_decision
        assert.are.equal("liastrum_transmuter", d and d.type)
        assert.are.same({ "Enforce Balance" }, d.context.playable)
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.are.equal(0, State.players.player1.echo)
        assert.is_false(in_hand("player1", "Enforce Balance"))
    end)

    it("FX1c. without the Focus the price is printed - 2: echo 1 pays 1", function()
        transmuter_board(1, false)
        assert.are.equal("liastrum_transmuter", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.is_false(in_hand("player1", "Enforce Balance"), "fixture: the cast went through")
        -- catches: a Focus discount applied with no Focus up (the wrong function)
        assert.are.equal(0, State.players.player1.echo)
    end)

    it("FX1e. fired INSIDE another free cast (the flag names Red): the price ignores that flag", function()
        card_unit("foc", "player1", { 0, 1, 0 }, { card_name = FOCUS })
        card_unit("e1", "player2", { -20, 1, -20 })
        State.players.player1.echo = 0
        Engagement.update()
        activate("foc")
        Legacies._register_liastrum_transmuter("player1")
        table.insert(State.players.player1.hand, "Enforce Balance")
        -- An outer free cast (e.g. Echo of Sarstan's) is resolving for Red.
        State.current_activation._free_next_spell = "player1"
        Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
        -- catches: get_echo_cost read with the outer flag up (price 0 -> offered at 0 echo)
        assert.is_nil(State.pending_decision)
        assert.are.equal("player1", State.current_activation._free_next_spell, "the outer flag is put back")
    end)

    it("FX1d. echo 0, no Focus: nothing playable, no prompt", function()
        transmuter_board(0, false)
        assert.is_nil(State.pending_decision)
        assert.is_true(in_hand("player1", "Enforce Balance"))
    end)
end)

-- =========================================================================
-- FX2 / FX3 (MINOR-1): echo < reserve -> refused up front, nothing spent
-- =========================================================================

describe("S74 FS: a cast whose unit no payment can afford is refused before payment", function()
    local function griza_db(echo, bot)
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = echo
        if bot then
            State.bot_players = { player1 = true }
        end
        Engagement.update()
        activate("griza")
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, CHEAP)
    end

    local function cast_db()
        local got = {}
        Spells.play_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } }, function(r)
            table.insert(got, r)
        end)
        return got
    end

    it("FX2 (FLIPPED). human, echo 2 < the unit's 3: no Sacrifice offer, nothing spent", function()
        griza_db(2)
        local got = cast_db()
        -- catches: the up-front refusal removed (the prompt was raised; Yes took 4 health)
        assert.is_nil(State.pending_decision, "no soul_sacrifice prompt")
        assert.are.equal(1, #got)
        assert.is_false(got[1].valid)
        assert.are.equal("insufficient echo", got[1].reason, "a true shortfall keeps its reason")
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(2, State.players.player1.echo)
        assert.is_true(in_hand("player1", "Dimension Breach"))
        assert.is_true(in_hand("player1", CHEAP))
        assert.is_false(deployed("player1", CHEAP))
    end)

    it("FX3 (FLIPPED). bot, echo 2: no silent sacrifice, nothing spent", function()
        griza_db(2, true)
        local got = cast_db()
        assert.is_false(got[1] and got[1].valid == true)
        -- catches: the bot branch sacrificing whenever echo < cost
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(2, State.players.player1.echo)
        assert.is_true(in_hand("player1", "Dimension Breach"))
        assert.is_false(deployed("player1", CHEAP))
    end)

    it("FX3b (FLIPPED S92). bot, echo 5 (5 - 4 < 3, 5 >= 3): asked; the sacrifice makes the unit affordable", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: a bot seat that can be asked is asked; the
        -- prompt's spendable echo (5 - 3 = 2 < 4) is what Bot.SPECIFIC reads.
        griza_db(5, true)
        local got = cast_db()
        -- catches: the soul_sacrifice bot gate back
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(2, State.pending_decision.context.echo)
        State.resolve_decision({ sacrifice = true })
        assert.is_true(got[1] and got[1].valid == true, tostring(got[1] and got[1].reason))
        assert.are.equal(10, State.units.griza.health, "the 4 paid with health")
        assert.are.equal(2, State.players.player1.echo, "5 - the unit's 3")
        assert.is_true(deployed("player1", CHEAP))
    end)

    it(
        "FX3bu (undriven). bot, echo 5 (5 - 4 < 3, 5 >= 3): the sacrifice makes the unit affordable, it deploys",
        function()
            -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
            -- it, so the engine keeps the old gate -- the original pin, kept.
            griza_db(5, true)
            local got = cast_db()
            -- catches: the bot branch paying echo whenever echo >= cost (the old rule)
            assert.is_nil(State.pending_decision, "a bot is never asked")
            assert.is_true(got[1] and got[1].valid == true, tostring(got[1] and got[1].reason))
            assert.are.equal(10, State.units.griza.health, "the 4 paid with health")
            assert.are.equal(2, State.players.player1.echo, "5 - the unit's 3")
            assert.is_true(deployed("player1", CHEAP))
        end
    )

    it("FX3c (FLIPPED S92). bot, echo 7 (7 - 4 = 3 >= 3): asked; its No pays echo, the unit deploys", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: asked like any seat; the old automatic
        -- threshold is pinned by FX3e on the path that cannot ask.
        griza_db(7, true)
        local got = cast_db()
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(4, State.pending_decision.context.echo)
        State.resolve_decision({ sacrifice = false })
        assert.is_true(got[1] and got[1].valid == true, tostring(got[1] and got[1].reason))
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(0, State.players.player1.echo)
        assert.is_true(deployed("player1", CHEAP))
    end)

    it("FX3cu (undriven). bot, echo 7 (7 - 4 = 3 >= 3): pays echo, Griza untouched, the unit deploys", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        griza_db(7, true)
        local got = cast_db()
        -- catches: the bot threshold off by one (echo - cost > reserve)
        assert.is_true(got[1] and got[1].valid == true, tostring(got[1] and got[1].reason))
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(0, State.players.player1.echo)
        assert.is_true(deployed("player1", CHEAP))
    end)

    it("FX3e (S92). bot, no continuation (cannot be asked): the automatic rule and its threshold", function()
        -- The old FX3b / FX3c pins, moved to the one path that still answers
        -- for a bot without asking (Spells.pay_cast_cost with async_ok false).
        griza_db(5, true)
        local r = Spells.play_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } })
        -- catches: the bot branch paying echo whenever echo >= cost
        assert.is_nil(State.pending_decision, "nothing to ask: no continuation")
        assert.is_true(r and r.valid == true, tostring(r and r.reason))
        assert.are.equal(10, State.units.griza.health, "the 4 paid with health")
        reset_all()
        griza_db(7, true)
        r = Spells.play_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } })
        -- catches: the threshold off by one (echo - cost > reserve)
        assert.is_true(r and r.valid == true, tostring(r and r.reason))
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(0, State.players.player1.echo)
    end)

    it("FX3d. echo exactly the unit's cost (3) is NOT refused up front: the prompt is raised", function()
        griza_db(3)
        cast_db()
        -- catches: the up-front gate off by one (echo <= reserve)
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
    end)
end)

-- =========================================================================
-- MINOR-2: "Cancel cast" is not "Spell failed: insufficient echo"
-- =========================================================================

describe("S74 FS: the channel door names a cancelled cast", function()
    local function griza_db(echo)
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = echo
        Engagement.update()
        activate("griza")
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, CHEAP)
    end

    it("K1. No at the prompt (echo 5): '<card>: cast cancelled', the card released, no 'Spell failed'", function()
        griza_db(5)
        local released = 0
        Bridge.release_spell_drop = function()
            released = released + 1
        end
        local out = prints()
        Phases._action_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } })
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ sacrifice = false })
        -- catches: the cancel reported as an echo shortfall (MINOR-2)
        assert.is_false(any_has(out, "Spell failed"), table.concat(out, " | "))
        assert.is_true(any_has(out, "Dimension Breach: cast cancelled"), table.concat(out, " | "))
        assert.are.equal(1, released, "the dragged card still comes home")
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("K2. a true shortfall keeps its message (echo 2: refused up front)", function()
        griza_db(2)
        Bridge.release_spell_drop = function() end
        local out = prints()
        Phases._action_spell("player1", "Dimension Breach", { CHEAP, { 5, 1, 5 } })
        assert.is_true(any_has(out, "Spell failed: insufficient echo"), table.concat(out, " | "))
        assert.is_false(any_has(out, "cast cancelled"))
    end)
end)

-- =========================================================================
-- Consume Carcass: the banish is mirrored physically (side finding)
-- =========================================================================

describe("S74 FS: Consume Carcass moves the banished card on the table", function()
    local calls
    local function board(ret)
        calls = {}
        Bridge.move_card_from_discard_to_banish = function(owner, name)
            table.insert(calls, { owner = owner, name = name, banish_len = #State.players[owner].banish })
            return ret
        end
        card_unit("r1", "player1", { 0, 1, 0 })
        card_unit("ally", "player1", { 3, 1, 0 }, { health = 2 })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 10
        Engagement.update()
        activate("r1")
        table.insert(State.players.player2.discard, OTHER)
        table.insert(State.players.player1.hand, "Consume Carcass")
    end

    it("CC1. the opponent's carcass: the Bridge mirror moves it to the OWNER's (Blue's) banish", function()
        board(true)
        local r = Spells.play_spell("player1", "Consume Carcass", { "player2", OTHER, "ally" })
        assert.is_true(r and r.valid, tostring(r and r.reason))
        assert.are.same({ OTHER }, State.players.player2.banish)
        -- catches: the logical-only move (no physical mirror -- the defect)
        assert.are.equal(1, #calls)
        -- catches: the mirror sent to the caster's pile
        assert.are.equal("player2", calls[1].owner)
        assert.are.equal(OTHER, calls[1].name)
        -- catches: the mirror fired before the logical insert (the Bridge stacks by #banish)
        assert.are.equal(1, calls[1].banish_len)
    end)

    it("CC2. a mirror that returns false prints a warning, the logical banish stands", function()
        board(false)
        local out = prints()
        Spells.play_spell("player1", "Consume Carcass", { "player2", OTHER, "ally" })
        assert.are.same({ OTHER }, State.players.player2.banish)
        -- catches: the false return swallowed silently
        assert.is_true(any_has(out, "[Consume Carcass]"), table.concat(out, " | "))
    end)

    it("CC3. a mirror that THROWS is contained (pcall'd): the heal still lands", function()
        board(true)
        Bridge.move_card_from_discard_to_banish = function()
            error("boom")
        end
        local out = prints()
        local r = Spells.play_spell("player1", "Consume Carcass", { "player2", OTHER, "ally" })
        assert.is_true(r and r.valid, tostring(r and r.reason))
        assert.are.equal(5, State.units.ally.health, "2 + 3 recovered")
        assert.is_true(any_has(out, "[Consume Carcass]"), table.concat(out, " | "))
    end)

    it("CC4. Mystic Reverberation's `part` replay heals only: no second banish, no mirror", function()
        board(true)
        table.insert(State.players.player2.discard, OTHER)
        local res = nil
        -- The full original array is handed in, so a mutation routing the
        -- `part` atom back through the resolver WOULD banish here.
        Spells.replay_effect({
            card_name = "Consume Carcass",
            player_key = "player1",
            targets = { "player2", OTHER, "ally" },
            substitute_id = "ally",
            atom = { kind = "heal", amount = 3 },
            done = function(r)
                res = r
            end,
        })
        assert.is_true(res and res.replayed == true, tostring(res and res.reason))
        assert.are.equal(5, State.units.ally.health)
        assert.are.equal(0, #calls)
        assert.are.equal(0, #State.players.player2.banish)
        assert.are.equal(2, #State.players.player2.discard)
    end)
end)
