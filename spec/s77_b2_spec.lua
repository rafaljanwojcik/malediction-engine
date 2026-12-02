-- S77 / D-3 batch 3, builder B2: CATALYST 2 (Liastrum Accumulator, basic,
-- Conclave of the Spheres; it also carries Spell Focus 1).
--
--   "Whenever you play a spell during the activation of a unit within 6
--    inches, you may exhaust this unit. If you do, reduce the cost of that
--    spell by 2."
--
-- Delegated rulings CA-a .. CA-e (docs/progress, S77). The offer lives in the
-- cast-cost seam, Spells.pay_cast_cost, BEFORE any payment (the S-21 reserve
-- shape), so every door that charges echo through the seam reaches it: the
-- channel door (Spells.play_spell -- the action menu AND a card drop, both via
-- Phases._action_spell), the proactive swift wrapper and the reactive swift
-- window (effects/spells_swift.lua).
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

local saved_radius
local saved_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    saved_radius = Bridge.get_base_radius
    saved_print = _G.printToAll
end)

after_each(function()
    State.set_bot_driving(false)
    Bridge.get_base_radius = saved_radius
    _G.printToAll = saved_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Flow._record = nil
    Bridge._pending_spell_drop = nil
    _tts_mock.restore()
end)

-- =========================================================================
-- Fixtures: real CARD_DB rows, real spells
-- =========================================================================

local ACC = "Liastrum Accumulator" -- unit, echo 3: Spell Focus 1 + Catalyst 2
local OTHER = "Boneclaw Raider" -- unit, no cost skill
local GRIZA = "Griza, Lingering Wound" -- seeker: Soul Sacrifice
local HEAL = "Healing Light" -- channel 2, an ally recovers 5
local UNMAKE = "Unmake" -- channel 5, deal 10 damage to a unit
local DROWN = "Drown in Oblivion" -- swift 2, any time
local POD = "Price of Devotion" -- swift 2, reaction (ally_lethal_damage)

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

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function in_hand(pk, name)
    for _, c in ipairs(State.players[pk].hand) do
        if c == name then
            return true
        end
    end
    return false
end

local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        table.insert(got, r)
    end)
    return got, ret
end

local function pending()
    return State.pending_decision
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function recorder()
    local seen = {}
    State._on_pending_decision = function(d)
        table.insert(seen, d)
    end
    return seen
end

local function count_type(seen, ty)
    local n = 0
    for _, d in ipairs(seen) do
        if d.type == ty then
            n = n + 1
        end
    end
    return n
end

---Every charged cost a cast frame was built with (Spells.cast_frame_context).
local function charged_spy()
    local charged = {}
    local orig = Spells.cast_frame_context
    Spells.cast_frame_context = function(pk, name, c, extra)
        table.insert(charged, c)
        return orig(pk, name, c, extra)
    end
    return charged, function()
        Spells.cast_frame_context = orig
    end
end

local YES = { exhaust = true }
local NO = { exhaust = false }

---Red's active Boneclaw Raider `act` at the origin, Red's Accumulator `acc`
---whose CENTRE is `dist` inches east of it (default 7: rim 5.5" at the 0.75"
---fallback radius), a Blue unit far off, a damaged Red ally `ally` beside the
---active unit. Red has `echo` echo (default 10).
local function board(opts)
    opts = opts or {}
    card_unit("act", "player1", { 0, 1, 0 })
    card_unit("acc", "player1", { opts.dist or 7, 1, 0 }, { card_name = ACC })
    card_unit("ally", "player1", { 0, 1, 3 }, { health = 4 })
    card_unit("p2u", "player2", { -20, 1, -20 })
    State.players.player1.echo = opts.echo or 10
    State.players.player2.echo = 10
    Engagement.update()
    activate("act")
end

-- =========================================================================
describe("S77 B2 -- Catalyst: fixture and registry", function()
    it("C0. the real row: Liastrum Accumulator carries Catalyst 2 and Spell Focus 1; the spells' costs", function()
        local lv = {}
        for _, s in ipairs(CARD_DB[ACC].skills or {}) do
            lv[s.name] = s.level
        end
        assert.are.equal(2, lv["Catalyst"])
        assert.are.equal(1, lv["Spell Focus"])
        assert.are.equal("basic", CARD_DB[ACC].rank)
        assert.are.equal(2, Spells.DEFINITIONS[HEAL].echo_cost)
        assert.are.equal(5, Spells.DEFINITIONS[UNMAKE].echo_cost)
        assert.are.equal(2, Spells.DEFINITIONS[DROWN].echo_cost)
        assert.are.equal(2, Spells.DEFINITIONS[POD].echo_cost)
    end)

    it("C1. Catalyst has left UNIMPLEMENTED_SKILLS and reads implemented", function()
        -- catches: the declaration line left in (the S56 gate would strip it)
        assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS["Catalyst"])
        assert.is_true(EffectRegistry.is_skill_implemented("Catalyst"))
    end)

    it("C2. the constants: 6 inches, 2 echo", function()
        assert.are.equal(6, Spells.CATALYST_RANGE_INCHES)
        assert.are.equal(2, Spells.CATALYST_REDUCTION)
    end)
end)

-- =========================================================================
describe("S77 B2 -- Catalyst: the doors", function()
    it(
        "D1. the channel door (Spells.play_spell): offered before payment; Yes charges 3 for Unmake, exhausts",
        function()
            board()
            card_unit("tgt", "player2", { -3, 1, 0 })
            hand("player1", UNMAKE)
            local charged, restore = charged_spy()
            local got, ret = cast("player1", UNMAKE, { "tgt" })
            assert.is_nil(ret, "suspended on the offer")
            local d = pending()
            assert.are.equal("catalyst", d and d.type)
            assert.are.equal("player1", d.player_key)
            assert.are.equal("acc", d.unit_id)
            assert.are.equal(UNMAKE, d.context.card_name)
            assert.are.equal(5, d.context.cost)
            assert.are.equal(3, d.context.reduced_cost)
            assert.are.equal(ACC, d.context.unit_card)
            -- nothing spent, nothing exhausted before the answer
            assert.are.equal(10, State.players.player1.echo)
            assert.is_false(State.units.acc.exhausted == true)
            State.resolve_decision(YES)
            restore()
            assert.is_true(got[1] and got[1].valid)
            -- catches: the reduction dropped, or applied twice
            assert.are.equal(7, State.players.player1.echo)
            -- catches: the exhaust never paid
            assert.is_true(State.units.acc.exhausted == true)
            -- catches: the frame recording the pre-Catalyst price
            assert.are.same({ 3 }, charged)
        end
    )

    it("D1b. No: the full 5 is charged and the Accumulator stays ready", function()
        board()
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE)
        local got = cast("player1", UNMAKE, { "tgt" })
        State.resolve_decision(NO)
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(5, State.players.player1.echo)
        -- catches: exhausting on a No
        assert.is_false(State.units.acc.exhausted == true)
    end)

    it("D1c. the action-menu / card-drop door (Phases._action_spell) reaches the same offer", function()
        board()
        hand("player1", HEAL)
        Phases._action_spell("player1", HEAL, { "ally" })
        assert.are.equal("catalyst", pending_type())
        State.resolve_decision(YES)
        assert.are.equal(10, State.players.player1.echo, "Healing Light 2 - 2 = 0")
        assert.are.equal(9, State.units.ally.health)
        assert.is_true(State.units.acc.exhausted == true)
    end)

    it("D2. the proactive swift door (SpellsSwift's play_spell wrapper): Drown in Oblivion at 0", function()
        board()
        hand("player1", DROWN)
        local charged, restore = charged_spy()
        local got = cast("player1", DROWN, {})
        assert.are.equal("catalyst", pending_type())
        assert.are.equal(2, pending().context.cost)
        State.resolve_decision(YES)
        restore()
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        -- catches: the swift wrapper not threading the charged cost
        assert.are.equal(10, State.players.player1.echo)
        assert.are.same({ 0 }, charged)
        assert.is_true(State.units.acc.exhausted == true)
    end)

    it("D3. the reactive swift door, FOE active: Blue's Accumulator within 6\" of Red's active unit", function()
        card_unit("act", "player1", { 0, 1, 0 })
        card_unit("bacc", "player2", { -7, 1, 0 }, { card_name = ACC })
        card_unit("w", "player2", { -10, 1, 5 }, { health = 4 })
        card_unit("w2", "player2", { -10, 1, 8 }, { health = 5 })
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        Engagement.update()
        activate("act")
        hand("player2", POD)
        Combat.apply_damage("w", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", pending_type())
        State.resolve_decision({ card_name = POD, targets = { "w", "w2", 4 } })
        local d = pending()
        -- catches: the offer keyed to the ACTIVE unit's owner, not the caster
        assert.are.equal("catalyst", d and d.type)
        assert.are.equal("player2", d.player_key, "the bearer's owner's seat")
        assert.are.equal("bacc", d.unit_id)
        local charged, restore = charged_spy()
        State.resolve_decision(YES)
        restore()
        assert.are.equal(10, State.players.player2.echo, "Price of Devotion 2 - 2 = 0")
        assert.is_true(State.units.bacc.exhausted == true)
        -- catches: the reactive door building its frame at the pre-Catalyst price
        assert.are.same({ 0 }, charged)
    end)

    it(
        "D4. a free cast (cost 0: Echo of Sarstan / Spell Plunder / the Transmuter's nested cast) is not offered",
        function()
            board()
            hand("player1", HEAL)
            State.current_activation._free_next_spell = "player1"
            local seen = recorder()
            local got = cast("player1", HEAL, { "ally" })
            -- catches: CA-c's cost > 0 gate dropped
            assert.are.equal(0, count_type(seen, "catalyst"))
            assert.is_true(got[1] and got[1].valid)
            assert.is_false(State.units.acc.exhausted == true)
        end
    )

    it("D5. a caller that cannot wait (no continuation) is not offered and pays full", function()
        board()
        hand("player1", HEAL)
        local seen = recorder()
        local r = Spells.play_spell("player1", HEAL, { "ally" })
        assert.is_true(r and r.valid)
        assert.are.equal(0, count_type(seen, "catalyst"))
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("D6. a slot already holding a decision: not offered, pays full (never clobbers)", function()
        board()
        hand("player1", HEAL)
        local seen = recorder()
        local other = { type = "die_roll", player_key = "player1", callback = function() end }
        State.pending_decision = other
        local got = {}
        Spells.pay_cast_cost("player1", HEAL, 2, true, function(ok, reason, c)
            table.insert(got, { ok, reason, c })
        end)
        assert.are.equal(0, count_type(seen, "catalyst"))
        assert.are.same({ { true, nil, 2 } }, got)
        assert.are.equal(other, State.pending_decision)
        State.pending_decision = nil
    end)
end)

-- =========================================================================
describe("S77 B2 -- Catalyst: stacking, order, floor", function()
    local function two(opts)
        opts = opts or {}
        card_unit("act", "player1", { 0, 1, 0 }, { card_name = opts.active_card })
        card_unit("acc_b", "player1", { 0, 1, 7 }, { card_name = ACC })
        card_unit("acc_a", "player1", { 7, 1, 0 }, { card_name = ACC })
        if opts.third then
            card_unit("acc_c", "player1", { -7, 1, 0 }, { card_name = ACC })
        end
        card_unit("tgt", "player2", { 0, 1, -3 })
        State.players.player1.echo = opts.echo or 10
        Engagement.update()
        activate("act")
    end

    it("S1. two Accumulators: offered one at a time in id order, each -2 (Unmake 5 -> 3 -> 1)", function()
        two()
        hand("player1", UNMAKE)
        local charged, restore = charged_spy()
        local got = cast("player1", UNMAKE, { "tgt" })
        -- catches: pairs() order instead of the sorted id order
        assert.are.equal("acc_a", pending().unit_id)
        assert.are.equal(5, pending().context.cost)
        State.resolve_decision(YES)
        assert.are.equal("catalyst", pending_type())
        assert.are.equal("acc_b", pending().unit_id)
        -- catches: the second offer not seeing the first reduction
        assert.are.equal(3, pending().context.cost)
        assert.is_false(State.units.acc_a.exhausted == true, "the exhaust waits for the payment")
        State.resolve_decision(YES)
        restore()
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(9, State.players.player1.echo)
        assert.are.same({ 1 }, charged)
        assert.is_true(State.units.acc_a.exhausted == true)
        assert.is_true(State.units.acc_b.exhausted == true)
    end)

    it("S2. No to the first, Yes to the second: only the second is exhausted, charged 3", function()
        two()
        hand("player1", UNMAKE)
        cast("player1", UNMAKE, { "tgt" })
        State.resolve_decision(NO)
        assert.are.equal("acc_b", pending() and pending().unit_id)
        assert.are.equal(5, pending().context.cost)
        State.resolve_decision(YES)
        assert.are.equal(7, State.players.player1.echo)
        assert.is_false(State.units.acc_a.exhausted == true)
        assert.is_true(State.units.acc_b.exhausted == true)
    end)

    it("S3. the cost reaches 0: no further offer (three bearers, Healing Light 2)", function()
        two({ third = true })
        hand("player1", HEAL)
        local seen = recorder()
        local got = cast("player1", HEAL, { "act" })
        State.resolve_decision(YES)
        -- catches: offering the next bearer at cost 0
        assert.are.equal(1, count_type(seen, "catalyst"))
        assert.is_true(got[1] ~= nil)
        assert.are.equal(10, State.players.player1.echo)
        assert.is_true(State.units.acc_a.exhausted == true)
        assert.is_false(State.units.acc_b.exhausted == true)
        assert.is_false(State.units.acc_c.exhausted == true)
    end)

    it("S4. the 0 floor: Spell Focus 1 then Catalyst 2 on a 2-cost spell charges 0, never -1", function()
        -- The active unit is itself an Accumulator: it used Spell Focus, and it
        -- is exhausted (activation start), so it is never its own Catalyst.
        two({ active_card = ACC })
        APSkills.use_skill("act", "Spell Focus", {}, function() end)
        assert.is_true(State.current_activation.spell_focus_active == true, "fixture: Spell Focus did not fire")
        hand("player1", HEAL)
        local charged, restore = charged_spy()
        cast("player1", HEAL, { "act" })
        assert.are.equal("acc_a", pending() and pending().unit_id)
        -- the Focus is already under the price the offer quotes
        assert.are.equal(1, pending().context.cost)
        assert.are.equal(0, pending().context.reduced_cost)
        State.resolve_decision(YES)
        restore()
        -- catches: an unfloored subtraction (echo 11)
        assert.are.equal(10, State.players.player1.echo)
        assert.are.same({ 0 }, charged)
    end)

    it("S5. stacking with Spell Focus: Unmake 5 -> Focus 4 -> Catalyst 2 -> Catalyst 0", function()
        two({ active_card = ACC })
        APSkills.use_skill("act", "Spell Focus", {}, function() end)
        hand("player1", UNMAKE)
        local charged, restore = charged_spy()
        cast("player1", UNMAKE, { "tgt" })
        assert.are.equal(4, pending().context.cost)
        State.resolve_decision(YES)
        assert.are.equal(2, pending().context.cost)
        State.resolve_decision(YES)
        restore()
        assert.are.same({ 0 }, charged)
        assert.are.equal(10, State.players.player1.echo)
    end)

    it("S6. the activating Accumulator is never offered: it is exhausted at activation start", function()
        card_unit("act", "player1", { 0, 1, 0 }, { card_name = ACC })
        State.players.player1.echo = 10
        Engagement.update()
        activate("act")
        assert.is_true(State.units.act.exhausted == true, "Activation Exhausts Immediately")
        hand("player1", HEAL)
        local seen = recorder()
        cast("player1", HEAL, { "act" })
        -- catches: the not-exhausted gate dropped (a bearer within 0" of itself)
        assert.are.equal(0, count_type(seen, "catalyst"))
        assert.are.equal(8, State.players.player1.echo)
    end)
end)

-- =========================================================================
describe("S77 B2 -- Catalyst: eligibility", function()
    it("E1. an exhausted Accumulator is not offered", function()
        board()
        State.units.acc.exhausted = true
        hand("player1", HEAL)
        local seen = recorder()
        cast("player1", HEAL, { "ally" })
        -- catches: the exhausted gate dropped
        assert.are.equal(0, count_type(seen, "catalyst"))
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("E2. an absent Accumulator (removed) or one mid-defeat is not offered", function()
        board()
        State.units.acc._defeating = true
        hand("player1", HEAL, HEAL)
        local seen = recorder()
        cast("player1", HEAL, { "ally" })
        -- catches: the _defeating gate dropped
        assert.are.equal(0, count_type(seen, "catalyst"))
        State.units.acc = nil
        State.current_activation.channel_played = false
        cast("player1", HEAL, { "ally" })
        assert.are.equal(0, count_type(seen, "catalyst"))
    end)

    it("E3. an Accumulator at 0 health is not offered", function()
        board()
        State.units.acc.health = 0
        assert.are.same({}, Spells.catalyst_bearers("player1"))
    end)

    it("E4. the opponent's Accumulator beside Red's active unit is not offered to Red ('you')", function()
        card_unit("act", "player1", { 0, 1, 0 })
        card_unit("bacc", "player2", { 7, 1, 0 }, { card_name = ACC })
        card_unit("ally", "player1", { 0, 1, 3 }, { health = 4 })
        State.players.player1.echo = 10
        Engagement.update()
        activate("act")
        hand("player1", HEAL)
        local seen = recorder()
        cast("player1", HEAL, { "ally" })
        -- catches: the owner gate dropped
        assert.are.equal(0, count_type(seen, "catalyst"))
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("E5. 'you' is the CURRENT owner: a taken-over Accumulator answers to its new owner", function()
        board()
        State.units.acc.owner = "player2"
        assert.are.same({}, Spells.catalyst_bearers("player1"))
        assert.are.same({ "acc" }, Spells.catalyst_bearers("player2"))
    end)

    it("E6. no activation: no bearer (the 'during the activation' clause)", function()
        board()
        -- Only units within 6" of each other remain, so no stand-in "active"
        -- unit could make the bearer eligible.
        State.units.ally = nil
        State.units.p2u = nil
        State.current_activation = nil
        assert.are.same({}, Spells.catalyst_bearers("player1"))
    end)

    it("E7. a skill-less copy of the row is not a bearer (the skill, not the card name, is read)", function()
        board()
        EffectRegistry.deregister_unit("acc")
        State.units.acc.skills = { { name = "Spell Focus", level = 1 } }
        assert.are.same({}, Spells.catalyst_bearers("player1"))
    end)
end)

-- =========================================================================
describe("S77 B2 -- Catalyst: the 6-inch rim test", function()
    it('R1. rim exactly 6.0 (centre 7.5 at the 0.75" fallback radius): offered', function()
        board({ dist = 7.5 })
        assert.are.same({ "acc" }, Spells.catalyst_bearers("player1"))
    end)

    it("R2. rim 6.1 (centre 7.6): not offered", function()
        board({ dist = 7.6 })
        -- catches: a wider range (7) or a centre-to-centre test at a larger radius
        assert.are.same({}, Spells.catalyst_bearers("player1"))
    end)

    it('R3. vary the radius: centre 8.0 is out at 0.75", in at 1.0" bases (rim-to-rim, not centre)', function()
        board({ dist = 8 })
        assert.are.same({}, Spells.catalyst_bearers("player1"))
        State.units.acc.guid = "accg"
        State.units.act.guid = "actg"
        Bridge.get_base_radius = function()
            return 1.0
        end
        -- catches: a centre-to-centre read, or a hard-coded radius
        assert.are.same({ "acc" }, Spells.catalyst_bearers("player1"))
    end)

    it(
        "R4. measured from the ACTIVE unit, not the caster: Blue's bearer beside Blue's own unit, far from Red's",
        function()
            card_unit("act", "player1", { 0, 1, 0 })
            card_unit("bacc", "player2", { -20, 1, 0 }, { card_name = ACC })
            card_unit("w", "player2", { -21, 1, 3 }, { health = 4 })
            card_unit("w2", "player2", { -21, 1, 6 }, { health = 5 })
            State.players.player2.echo = 10
            Engagement.update()
            activate("act")
            hand("player2", POD)
            local seen = recorder()
            Combat.apply_damage("w", 9, { source = "spell" }, function() end)
            State.resolve_decision({ card_name = POD, targets = { "w", "w2", 4 } })
            -- catches: the range measured to the caster's own units / the target
            assert.are.equal(0, count_type(seen, "catalyst"))
            assert.are.equal(8, State.players.player2.echo)
        end
    )
end)

-- =========================================================================
describe("S77 B2 -- Catalyst: affordability, cancel and refusal", function()
    it("A1. echo 3, Unmake 5: castable (the Catalyst can bring it to 3); Yes resolves", function()
        board({ echo = 3 })
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE)
        -- catches: can_play_spell ignoring the reduction
        assert.is_true(Spells.can_play_spell("player1", UNMAKE).valid)
        local got = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("catalyst", pending_type())
        assert.is_true(pending().context.cancel_on_no == true)
        State.resolve_decision(YES)
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(0, State.players.player1.echo)
    end)

    it("A2. echo 3, Unmake 5, No: 'Cancel cast' -- refused 'cancelled', nothing spent, Accumulator ready", function()
        board({ echo = 3 })
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE)
        local got = cast("player1", UNMAKE, { "tgt" })
        State.resolve_decision(NO)
        assert.are.equal(1, #got)
        assert.is_false(got[1].valid)
        -- catches: the No reported as an echo shortfall
        assert.are.equal("cancelled", got[1].reason)
        assert.are.equal(3, State.players.player1.echo)
        assert.is_true(in_hand("player1", UNMAKE))
        assert.is_false(State.units.acc.exhausted == true)
        assert.is_nil(pending())
    end)

    it("A3. echo 2, Unmake 5, one Accumulator: still not castable (5 - 2 = 3 > 2)", function()
        board({ echo = 2 })
        hand("player1", UNMAKE)
        local r = Spells.can_play_spell("player1", UNMAKE)
        -- catches: a reduction counted twice / a missing bearer count
        assert.is_false(r.valid)
        assert.are.equal("insufficient echo", r.reason)
    end)

    it("A4. echo 10: the No reads 'Decline' -- cancel_on_no is false when the full price is payable", function()
        board()
        hand("player1", UNMAKE)
        cast("player1", UNMAKE, {})
        assert.is_false(pending().context.cancel_on_no == true)
    end)

    it("A5. the reactive scan offers Blue's 2-cost swift at echo 0 when Blue's bearer is in range", function()
        card_unit("act", "player1", { 0, 1, 0 })
        card_unit("bacc", "player2", { -7, 1, 0 }, { card_name = ACC })
        card_unit("w", "player2", { -10, 1, 5 }, { health = 4 })
        card_unit("w2", "player2", { -10, 1, 8 }, { health = 5 })
        State.players.player2.echo = 0
        Engagement.update()
        activate("act")
        hand("player2", POD)
        Combat.apply_damage("w", 9, { source = "spell" }, function() end)
        -- catches: the scan's affordability ignoring the Catalyst
        assert.are.equal("swift_reaction", pending_type())
        State.resolve_decision({ card_name = POD, targets = { "w", "w2", 4 } })
        assert.are.equal("catalyst", pending_type())
        State.resolve_decision(YES)
        assert.are.equal(0, State.players.player2.echo)
        assert.is_true(State.units.bacc.exhausted == true)
        assert.is_not_nil(State.units.w, "saved by Price of Devotion")
    end)

    it("A6. Yes, then Soul Sacrifice's 'Cancel cast' (Dimension Breach's reserve): Accumulator left READY", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("acc", "player1", { 7, 1, 0 }, { card_name = ACC })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 4
        Engagement.update()
        activate("griza")
        hand("player1", "Dimension Breach", ACC)
        local got = cast("player1", "Dimension Breach", { ACC, { 5, 1, 5 } })
        assert.are.equal("catalyst", pending_type())
        assert.are.equal(4, pending().context.cost)
        State.resolve_decision(YES)
        -- 4 - 2 = 2; the reserve (the unit's 3) leaves 1 spendable < 2
        assert.are.equal("soul_sacrifice", pending_type())
        assert.are.equal(2, pending().context.cost)
        State.resolve_decision({ sacrifice = false })
        assert.are.equal("cancelled", got[1] and got[1].reason)
        -- catches: the exhaust paid at the Yes instead of at the payment
        assert.is_false(State.units.acc.exhausted == true)
        assert.are.equal(4, State.players.player1.echo)
        assert.are.equal(14, State.units.griza.health)
    end)

    it("A6b. Yes, then Soul Sacrifice Yes: the cast pays 2 in health and the Accumulator is exhausted", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA })
        card_unit("acc", "player1", { 7, 1, 0 }, { card_name = ACC })
        card_unit("p2u", "player2", { -20, 1, -20 })
        State.players.player1.echo = 4
        Engagement.update()
        activate("griza")
        hand("player1", "Dimension Breach", ACC)
        local got = cast("player1", "Dimension Breach", { ACC, { 5, 1, 5 } })
        State.resolve_decision(YES)
        State.resolve_decision({ sacrifice = true })
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(12, State.units.griza.health, "the REDUCED cost in health")
        assert.is_true(State.units.acc.exhausted == true)
    end)

    it("A7. a cast refused up front (echo below the reserve) is never offered", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = OTHER })
        card_unit("acc", "player1", { 7, 1, 0 }, { card_name = ACC })
        State.players.player1.echo = 4
        Engagement.update()
        activate("griza")
        local seen = recorder()
        local got = {}
        Spells.pay_cast_cost("player1", "Dimension Breach", 4, true, function(ok, reason)
            table.insert(got, { ok, reason })
        end, 5)
        -- catches: an offer the cast cannot use (echo 4 < reserve 5)
        assert.are.equal(0, count_type(seen, "catalyst"))
        assert.are.same({ { false, "insufficient echo" } }, got)
        assert.is_false(State.units.acc.exhausted == true)
    end)

    it("A8. a displaced offer (refuse_on_clobber): no reduction, the full price, the Accumulator ready", function()
        board()
        hand("player1", HEAL)
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal("catalyst", pending_type())
        assert.is_true(pending().refuse_on_clobber == true)
        State.set_pending_decision({ type = "die_roll", player_key = "player1", callback = function() end })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)
        assert.is_false(State.units.acc.exhausted == true)
        State.pending_decision = nil
    end)

    it("A9. a stale Yes (the bearer exhausted before the answer) reads as No (G12)", function()
        board()
        hand("player1", HEAL)
        local got = cast("player1", HEAL, { "ally" })
        State.units.acc.exhausted = true
        State.resolve_decision(YES)
        assert.is_true(got[1] and got[1].valid)
        -- catches: trusting the Yes without a fresh read
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("A10. junk answers are a No ({exhaust=false}, nil, a string)", function()
        board()
        hand("player1", HEAL, HEAL, HEAL)
        for _, junk in ipairs({ NO, "yes", true }) do
            State.current_activation.channel_played = false
            State.players.player1.echo = 10
            cast("player1", HEAL, { "ally" })
            assert.are.equal("catalyst", pending_type())
            State.resolve_decision(junk)
            -- catches: a truthiness test on the envelope
            assert.are.equal(8, State.players.player1.echo, tostring(junk))
            assert.is_false(State.units.acc.exhausted == true)
        end
    end)

    it("A11. the channel door names the cancel: '<card>: cast cancelled', the dragged card released", function()
        board({ echo = 3 })
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE)
        local released = 0
        Bridge.release_spell_drop = function()
            released = released + 1
        end
        local out = {}
        _G.printToAll = function(msg)
            table.insert(out, tostring(msg))
        end
        Phases._action_spell("player1", UNMAKE, { "tgt" })
        assert.are.equal("catalyst", pending_type())
        State.resolve_decision(NO)
        local joined = table.concat(out, " | ")
        assert.is_truthy(joined:find("Unmake: cast cancelled", 1, true), joined)
        assert.are.equal(1, released)
    end)
end)

-- =========================================================================
describe("S77 B2 -- Catalyst: the seam's own gaps (red-first against mutations)", function()
    it("G1. a displaced FIRST offer never re-offers the second bearer over the displacer", function()
        card_unit("act", "player1", { 0, 1, 0 })
        card_unit("acc_a", "player1", { 7, 1, 0 }, { card_name = ACC })
        card_unit("acc_b", "player1", { 0, 1, 7 }, { card_name = ACC })
        card_unit("ally", "player1", { 0, 1, 3 }, { health = 4 })
        State.players.player1.echo = 10
        Engagement.update()
        activate("act")
        hand("player1", HEAL)
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal("acc_a", pending() and pending().unit_id)
        local displacer = { type = "die_roll", player_key = "player1", callback = function() end }
        State.set_pending_decision(displacer)
        -- catches: on_refused moving on to the next offer (which would clobber)
        assert.are.equal(displacer, State.pending_decision)
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)
        State.pending_decision = nil
    end)

    it("G2. the reserve in the Cancel-cast test: Dimension Breach 4 + unit 3 at echo 5, no Griza", function()
        board({ echo = 5 })
        hand("player1", "Dimension Breach", ACC)
        local got = cast("player1", "Dimension Breach", { ACC, { 5, 1, 5 } })
        assert.are.equal("catalyst", pending_type())
        -- 5 - 4 = 1 cannot cover the unit's 3, so declining cancels
        -- catches: the reserve dropped from `payable`
        assert.is_true(pending().context.cancel_on_no == true)
        State.resolve_decision(NO)
        assert.are.equal("cancelled", got[1] and got[1].reason)
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("G2b. ... and Yes deploys: the spell at 2, the unit's 3, echo 0", function()
        board({ echo = 5 })
        hand("player1", "Dimension Breach", ACC)
        local got = cast("player1", "Dimension Breach", { ACC, { 5, 1, 5 } })
        State.resolve_decision(YES)
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(0, State.players.player1.echo)
    end)

    it("G3. Dimension Breach's hand picker counts the Catalyst (echo 5: the 3-echo unit is offered)", function()
        board({ echo = 5 })
        local slot = Spells.DEFINITIONS["Dimension Breach"].target_slots[1]
        -- catches: _hand_unit_affordable pricing the spell without the Catalyst
        assert.is_true(slot.card_filter(CARD_DB[ACC], ACC, {}, {}, "player1"))
        State.units.acc.exhausted = true
        assert.is_false(slot.card_filter(CARD_DB[ACC], ACC, {}, {}, "player1"))
    end)

    it("G4. Soul Sacrifice at the REDUCED price: Griza at 4 health cannot pay Unmake's 5 but can pay 3", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = GRIZA, health = 4 })
        card_unit("acc", "player1", { 7, 1, 0 }, { card_name = ACC })
        card_unit("tgt", "player2", { -3, 1, 0 })
        State.players.player1.echo = 0
        Engagement.update()
        activate("griza")
        hand("player1", UNMAKE)
        -- catches: cast_cost_affordable not asking Soul Sacrifice about the low price
        assert.is_true(Spells.can_play_spell("player1", UNMAKE).valid)
        local got = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("catalyst", pending_type())
        assert.is_true(pending().context.cancel_on_no == true)
        State.resolve_decision(YES)
        assert.are.equal("soul_sacrifice", pending_type())
        State.resolve_decision({ sacrifice = true })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(1, State.units.griza.health)
        assert.is_true(State.units.acc.exhausted == true)
    end)

    it("G6. Spells.offer_catalyst standalone (the hook for doors that charge outside the seam)", function()
        board()
        local got = {}
        Spells.offer_catalyst("player1", UNMAKE, 4, true, 0, function(ok, reason, price, commit)
            table.insert(got, { ok = ok, reason = reason, price = price, commit = commit })
        end)
        assert.are.equal("catalyst", pending_type())
        State.resolve_decision(YES)
        assert.are.equal(1, #got)
        assert.is_true(got[1].ok)
        assert.are.equal(2, got[1].price)
        -- nothing exhausted until the caller commits (its cast paid)
        assert.is_false(State.units.acc.exhausted == true)
        got[1].commit()
        assert.is_true(State.units.acc.exhausted == true)
        -- and nothing was charged by the offer itself
        assert.are.equal(10, State.players.player1.echo)
    end)

    it("G5. catalyst_min_cost counts every bearer: two -> 5 becomes 1", function()
        card_unit("act", "player1", { 0, 1, 0 })
        card_unit("acc_a", "player1", { 7, 1, 0 }, { card_name = ACC })
        card_unit("acc_b", "player1", { 0, 1, 7 }, { card_name = ACC })
        Engagement.update()
        activate("act")
        assert.are.equal(1, Spells.catalyst_min_cost("player1", 5))
        assert.are.equal(0, Spells.catalyst_min_cost("player1", 3))
        assert.are.equal(0, Spells.catalyst_min_cost("player1", 0))
    end)
end)

-- =========================================================================
describe("S77 B2 -- Catalyst: bot seat", function()
    it("B1 (FLIPPED S92). a bot seat IS offered the Catalyst; its No pays full price", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player1 = true }
        hand("player1", HEAL)
        local seen = recorder()
        local got = cast("player1", HEAL, { "ally" })
        -- catches: the catalyst_bearers bot gate back
        assert.are.equal(1, count_type(seen, "catalyst"))
        State.resolve_decision(NO)
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)
        assert.is_false(State.units.acc.exhausted == true)
    end)

    it("B1u (undriven). a bot seat is never asked and declines: full price, the Accumulator ready", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player1 = true }
        hand("player1", HEAL)
        local seen = recorder()
        local got = cast("player1", HEAL, { "ally" })
        -- catches: the bot gate dropped (a prompt nobody answers)
        assert.are.equal(0, count_type(seen, "catalyst"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)
        assert.is_false(State.units.acc.exhausted == true)
    end)

    it("B2 (FLIPPED S92). a bot's affordability IS widened by the Catalyst it may now take", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92: the bot is asked, so the seam can take the -2 for it; the
        -- affordability gate reads the same bearers as for any seat.
        board({ echo = 3 })
        State.bot_players = { player1 = true }
        hand("player1", UNMAKE)
        -- catches: catalyst_min_cost still empty for a bot seat
        assert.is_true(Spells.can_play_spell("player1", UNMAKE).valid)
    end)

    it("B2u (undriven). a bot's affordability is NOT widened by a Catalyst it will never take", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board({ echo = 3 })
        State.bot_players = { player1 = true }
        hand("player1", UNMAKE)
        -- catches: can_play_spell offering a bot a cast its seam then refuses
        assert.is_false(Spells.can_play_spell("player1", UNMAKE).valid)
    end)
end)

-- =========================================================================
describe("S77 B2 -- the catalyst HUD prompt", function()
    local texts
    local function spy()
        texts = {}
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
    end

    it("U1. names the unit, the spell and the 2; no seat in the sentence; Exhaust / Decline", function()
        spy()
        assert.is_true(UI_Decision.show({
            type = "catalyst",
            player_key = "player1",
            unit_id = "acc",
            context = { card_name = UNMAKE, cost = 5, reduced_cost = 3, unit_id = "acc", unit_card = ACC },
        }))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("CATALYST", 1, true), t)
        assert.is_truthy(t:find("exhaust Liastrum Accumulator", 1, true), t)
        assert.is_truthy(t:find("Unmake's cost by 2", 1, true), t)
        assert.is_nil(t:find("Red:", 1, true))
        assert.is_nil(t:find("Player 1", 1, true))
        assert.are.equal("Exhaust", texts.enginePromptBtn1)
        assert.are.equal("Decline", texts.enginePromptBtn2)
    end)

    it("U2. when declining cancels the cast, the second button reads Cancel cast", function()
        spy()
        assert.is_true(UI_Decision.show({
            type = "catalyst",
            player_key = "player1",
            unit_id = "acc",
            context = { card_name = UNMAKE, cost = 5, reduced_cost = 3, unit_card = ACC, cancel_on_no = true },
        }))
        assert.are.equal("Cancel cast", texts.enginePromptBtn2)
    end)

    it("U3. both buttons resolve with table envelopes", function()
        local resolved
        local function slot()
            State.pending_decision = {
                type = "catalyst",
                player_key = "player1",
                callback = function(c)
                    resolved = c
                end,
            }
        end
        slot()
        onDecisionBtn1({ color = "Red" })
        assert.are.same({ exhaust = true }, resolved)
        slot()
        onDecisionBtn2({ color = "Red" })
        assert.are.same({ exhaust = false }, resolved)
    end)
end)

-- =========================================================================
describe("S77 B2 -- Catalyst: reload (G36)", function()
    local function reload()
        local rec = Flow.capture()
        local saved = State.serialize()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Flow._record = nil
        State.init()
        State.deserialize(saved)
        Flow.load_record(rec)
        Flow.settle_logical()
        Flow.rehydrate_after_load()
        return rec
    end

    it("L1. the census row: catalyst is Flow B, its loss a 'spell cast'", function()
        assert.are.equal("B", Flow.CLASS.catalyst)
    end)

    it("L2. a reload AT the offer: no echo charged, no Accumulator exhausted, the card in hand", function()
        board()
        hand("player1", UNMAKE)
        card_unit("tgt", "player2", { -3, 1, 0 })
        local got = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("catalyst", pending_type())
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        local rec = reload()
        assert.are.equal("B", rec.pending and rec.pending.class)
        assert.are.equal(0, #got, "the cast never completed")
        assert.are.equal(10, State.players.player1.echo)
        assert.is_false(State.units.acc.exhausted == true)
        assert.is_true(in_hand("player1", UNMAKE))
        assert.are.equal(12, State.units.tgt.health)
        local joined = table.concat(lines, " | ")
        assert.is_truthy(joined:find("Reloaded: Red's spell cast was abandoned.", 1, true), joined)
    end)

    it("L3. a reload at the SECOND offer (after a Yes): still nothing charged, both ready", function()
        card_unit("act", "player1", { 0, 1, 0 })
        card_unit("acc_a", "player1", { 7, 1, 0 }, { card_name = ACC })
        card_unit("acc_b", "player1", { 0, 1, 7 }, { card_name = ACC })
        card_unit("tgt", "player2", { 0, 1, -3 })
        State.players.player1.echo = 10
        Engagement.update()
        activate("act")
        hand("player1", UNMAKE)
        cast("player1", UNMAKE, { "tgt" })
        State.resolve_decision(YES)
        assert.are.equal("acc_b", pending() and pending().unit_id)
        reload()
        assert.are.equal(10, State.players.player1.echo)
        -- catches: the exhaust paid at the Yes (a reload would then keep it)
        assert.is_false(State.units.acc_a.exhausted == true)
        assert.is_false(State.units.acc_b.exhausted == true)
        assert.is_true(in_hand("player1", UNMAKE))
    end)

    it("L4. the offer's context is plain data (it serializes into the record)", function()
        board()
        hand("player1", HEAL)
        cast("player1", HEAL, { "ally" })
        local rec = Flow.capture()
        assert.are.equal("catalyst", rec.pending and rec.pending.type)
        assert.are.equal(HEAL, rec.pending.context and rec.pending.context.card_name)
    end)
end)
