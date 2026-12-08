-- S204 (Nar'Tak stage 7): Syphon and Harvest -- the discard reducers of the cast-cost seam.
--
--   Ka'Raa, Eyes of Avakra, Syphon 2: "Whenever you play a spell during this unit's activation, you may discard a
--   card. If you do, reduce the cost of that spell by 2."
--   Harvest N (a keyword on a spell card; Warana, Harvest 2, stage 11): "Whenever you play a spell, you may discard
--   this card. If you do, reduce the cost of that spell by N."
--
-- The offers live in the cast-cost seam's first stage (Spells.offer_catalyst, now an ordered list of reducer
-- offers: every Catalyst bearer, then Syphon, then each Harvest copy), BEFORE any payment, so every door that pays
-- through Spells.pay_cast_cost reaches them: the channel door (Spells.play_spell, the menu and a card drop through
-- Phases._action_spell), the proactive and the reactive swift doors. A card is discarded only when the cast pays
-- (accept-then-commit). The prompt is the generic `optional_discard` (spec/s204_optional_discard_spec.lua).
--
-- Rulings (docs/decisions.md, Nar'Tak stage 7): the spell being played cannot be discarded (owner 2026-11-16);
-- Syphon only while its bearer is the active unit and only for its owner's spells; Harvest at any time, one offer
-- per OTHER copy in hand; reductions after every other price modifier, floored at 0; a free cast raises no offer.
--
-- Written before Warana (stage 11) was supported: the Harvest examples give Drown in Oblivion a `harvest = 2` field
-- for the example only (HARVEST FIXTURE, restored after each example). Warana's own runs are in
-- spec/s208_warana_harvest_spec.lua.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local KARAA = "Ka'Raa, Eyes of Avakra"
local RAIDER = "Boneclaw Raider"
local ACC = "Liastrum Accumulator" -- Spell Focus 1 + Catalyst 2
local CHARM = "Intemerate Charm" -- Disruptor 3
local HEAL = "Healing Light" -- channel 2, an ally recovers 5
local UNMAKE = "Unmake" -- channel 5, deal 10 damage to a unit
local DROWN = "Drown in Oblivion" -- swift 2, any time
local POD = "Price of Devotion" -- swift 2, reaction (ally_lethal_damage)
local FILLER = "Tarok Beast" -- a unit card held in hand

local saved_terrain, saved_print, saved_drown_harvest
local said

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
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    saved_terrain = Terrain.get_terrain_with_skill
    saved_print = _G.printToAll
    saved_drown_harvest = Spells.DEFINITIONS[DROWN].harvest
    said = {}
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    Terrain.get_terrain_with_skill = saved_terrain
    _G.printToAll = saved_print
    Spells.DEFINITIONS[DROWN].harvest = saved_drown_harvest
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Bridge._pending_spell_drop = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name, opts)
    opts = opts or {}
    card_name = card_name or RAIDER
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
        health = opts.health or stats.hp,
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
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        table.insert(got, r)
    end)
    return got, ret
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

local function count_type(seen, ty, src)
    local n = 0
    for _, d in ipairs(seen) do
        if d.type == ty and (src == nil or (d.context and d.context.source == src)) then
            n = n + 1
        end
    end
    return n
end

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

local function chat_has(needle)
    for _, l in ipairs(said) do
        if l:find(needle, 1, true) then
            return true
        end
    end
    return false
end

---Red's Ka'Raa `kr` at the origin (activated unless `opts.no_activate`), a damaged Red ally `ally` beside it, a
---Blue unit far off. Red has `echo` echo (default 10).
local function board(opts)
    opts = opts or {}
    card_unit("kr", "player1", { 0, 1, 0 }, KARAA)
    card_unit("ally", "player1", { 0, 1, 3 }, RAIDER, { health = 4 })
    card_unit("far", "player2", { -20, 1, -20 })
    State.players.player1.echo = opts.echo or 10
    State.players.player2.echo = 10
    if not opts.no_activate then
        activate("kr")
    end
end

local function harvest_fixture()
    -- HARVEST FIXTURE (written before Warana, stage 11, was supported). For this example only, Drown in
    -- Oblivion carries the field the engine reads (`Spells.DEFINITIONS[name].harvest`). Restored in after_each.
    Spells.DEFINITIONS[DROWN].harvest = 2
end

-- =========================================================================
describe("S204 Syphon: the card and the skill", function()
    it("K0. the real row: Ka'Raa prints Discharge Spell 2 and Syphon 2, a unique 8-echo unit", function()
        local cd = CARD_DB[KARAA]
        assert.is_table(cd, "Ka'Raa is in CARD_DB")
        assert.are.equal("unit", cd.card_type)
        assert.are.equal("unique", cd.rank)
        assert.are.equal(8, cd.echo_cost)
        local lv = {}
        for _, s in ipairs(cd.skills) do
            lv[s.name] = s.level
        end
        assert.are.equal(2, lv["Syphon"])
        assert.are.equal(2, lv["Discharge Spell"])
        assert.are.same({ 3, 4, 2, 8, 6, 12, 14 }, {
            cd.stats.accuracy,
            cd.stats.power_hit,
            cd.stats.power_graze,
            cd.stats.range,
            cd.stats.speed,
            cd.stats.defense,
            cd.stats.health,
        })
        assert.is_table(SKILL_DB["Syphon"])
        assert.is_table(SKILL_DB["Discharge Spell"])
        -- Harvest stays held back in the taxonomy (S208 too): the keyword lives in Warana's spell definition.
        assert.is_nil(SKILL_DB["Harvest"])
    end)

    it("K1. Syphon is a BUILTIN skill and reads implemented", function()
        assert.is_true(EffectRegistry.BUILTIN_SKILLS["Syphon"] == true)
        assert.is_true(EffectRegistry.is_skill_implemented("Syphon"))
        assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS["Syphon"])
    end)
end)

-- =========================================================================
describe("S204 Syphon: the doors", function()
    it(
        "D1. the channel door: offered before payment, not the cast card; a discard charges 0 for Healing Light",
        function()
            board()
            hand("player1", HEAL, FILLER)
            local charged, restore = charged_spy()
            local got, ret = cast("player1", HEAL, { "ally" })
            assert.is_nil(ret, "suspended on the offer")
            local d = State.pending_decision
            assert.are.equal("optional_discard", d and d.type)
            assert.are.equal("player1", d.player_key)
            assert.are.equal("Syphon", d.context.source)
            assert.are.equal("kr", d.context.unit_id)
            assert.are.equal(HEAL, d.context.card_name)
            assert.are.equal(2, d.context.cost)
            assert.are.equal(0, d.context.reduced_cost)
            -- catches: the cast card offered as its own discard (owner ruling 2026-11-16)
            assert.are.same({ FILLER }, d.context.candidates)
            -- nothing spent, nothing discarded before the answer
            assert.are.equal(10, State.players.player1.echo)
            assert.are.equal(0, #State.players.player1.discard)
            State.resolve_decision({ card_name = FILLER })
            restore()
            assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
            assert.are.equal(10, State.players.player1.echo, "Healing Light 2 - 2 = 0")
            assert.are.same({ 0 }, charged)
            assert.are.equal(1, count(State.players.player1.discard, FILLER), "the discarded card is on the pile")
            assert.are.equal(0, count(State.players.player1.hand, FILLER))
            assert.are.equal(9, State.units.ally.health)
            assert.is_true(chat_has("[Syphon]"), "the discard is announced")
        end
    )

    it("D1b. Decline: the full price is charged and nothing is discarded", function()
        board()
        hand("player1", HEAL, FILLER)
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal("optional_discard", pending_type())
        State.resolve_decision("decline")
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.hand, FILLER))
        assert.are.equal(0, count(State.players.player1.discard, FILLER))
    end)

    it("D1c. an answer naming a card not on offer declines (the cast card itself, a card not held)", function()
        board()
        hand("player1", HEAL, FILLER)
        local got = cast("player1", HEAL, { "ally" })
        State.resolve_decision({ card_name = HEAL })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo, "the cast card is not a discard")
        assert.are.equal(1, count(State.players.player1.hand, FILLER))
    end)

    it("D2. the menu / card-drop door (Phases._action_spell) reaches the same offer", function()
        board()
        hand("player1", HEAL, FILLER)
        Phases._action_spell("player1", HEAL, { "ally" })
        assert.are.equal("optional_discard", pending_type())
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(9, State.units.ally.health)
    end)

    it("D3. the proactive swift door: Drown in Oblivion during Ka'Raa's activation", function()
        board()
        hand("player1", DROWN, FILLER)
        local charged, restore = charged_spy()
        local got = cast("player1", DROWN, {})
        assert.are.equal("optional_discard", pending_type())
        assert.are.equal(2, State.pending_decision.context.cost)
        State.resolve_decision({ card_name = FILLER })
        restore()
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(10, State.players.player1.echo)
        assert.are.same({ 0 }, charged)
    end)

    it("D4. the reactive swift door: Red's own reaction inside a window during Ka'Raa's activation", function()
        board()
        card_unit("w", "player1", { 10, 1, 5 }, RAIDER, { health = 4 })
        card_unit("w2", "player1", { 10, 1, 8 }, RAIDER, { health = 5 })
        hand("player1", POD, FILLER)
        Combat.apply_damage("w", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        local charged, restore = charged_spy()
        State.resolve_decision({ card_name = POD, targets = { "w", "w2", 4 } })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type, "the offer nests inside the window")
        assert.are.equal("player1", d.player_key)
        State.resolve_decision({ card_name = FILLER })
        restore()
        assert.are.same({ 0 }, charged, "Price of Devotion 2 - 2 = 0")
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.discard, FILLER))
    end)
end)

-- =========================================================================
describe("S204 Syphon: whose spells, when", function()
    it("W1. only during Ka'Raa's OWN activation: another Red unit active, no offer", function()
        board({ no_activate = true })
        card_unit("act", "player1", { 0, 1, -4 })
        activate("act")
        hand("player1", HEAL, FILLER)
        local seen = recorder()
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal(0, count_type(seen, "optional_discard"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("W2. the OPPONENT's spell during Ka'Raa's activation gets no Syphon offer", function()
        board()
        card_unit("w", "player2", { -10, 1, 5 }, RAIDER, { health = 4 })
        card_unit("w2", "player2", { -10, 1, 8 }, RAIDER, { health = 5 })
        hand("player2", POD, FILLER)
        local seen = recorder()
        Combat.apply_damage("w", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ card_name = POD, targets = { "w", "w2", 4 } })
        assert.are.equal(0, count_type(seen, "optional_discard"))
        assert.are.equal(8, State.players.player2.echo, "Blue paid in full")
        assert.are.equal(1, count(State.players.player2.hand, FILLER))
    end)

    it("W3. the cast card is the only card in hand: no offer; a second copy is offered", function()
        board()
        hand("player1", HEAL)
        local seen = recorder()
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal(0, count_type(seen, "optional_discard"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)

        reset_all()
        board()
        hand("player1", HEAL, HEAL)
        cast("player1", HEAL, { "ally" })
        assert.are.equal("optional_discard", pending_type())
        assert.are.same({ HEAL }, State.pending_decision.context.candidates, "the OTHER copy")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(0, count(State.players.player1.hand, HEAL))
        assert.are.equal(2, count(State.players.player1.discard, HEAL), "the cast copy and the discarded copy")
    end)

    it("W4. a free cast raises no offer", function()
        board()
        hand("player1", HEAL, FILLER)
        State.current_activation._free_next_spell = "player1"
        local seen = recorder()
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal(0, count_type(seen, "optional_discard"))
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(1, count(State.players.player1.hand, FILLER))
    end)

    it("W5. the reduction is the level: Unmake 5 -> 3; one offer per spell", function()
        board()
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE, FILLER, FILLER)
        local seen = recorder()
        local got = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal(3, State.pending_decision.context.reduced_cost)
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(1, count_type(seen, "optional_discard"), "one Syphon offer per spell played")
        assert.are.equal(7, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.hand, FILLER))
    end)
end)

-- =========================================================================
describe("S204 Syphon: affordability and accept-then-commit", function()
    it("A1. a price only Syphon brings within reach is legal; without a card to discard it is not", function()
        board({ echo = 0 })
        hand("player1", HEAL, FILLER)
        assert.is_true(Spells.can_play_spell("player1", HEAL).valid)
        assert.are.equal(0, Spells.catalyst_min_cost("player1", 2, HEAL))
        -- control: no card but the cast one
        State.players.player1.hand = { HEAL }
        local check = Spells.can_play_spell("player1", HEAL)
        assert.is_false(check.valid)
        assert.are.equal("insufficient echo", check.reason)
        assert.are.equal(2, Spells.catalyst_min_cost("player1", 2, HEAL))
    end)

    it("A2. control: Ka'Raa not active, the same hand cannot afford it", function()
        board({ echo = 0, no_activate = true })
        card_unit("act", "player1", { 0, 1, -4 })
        activate("act")
        hand("player1", HEAL, FILLER)
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid)
    end)

    it("A3. decline when only the discard pays: the cast is refused cleanly, nothing spent or moved", function()
        board({ echo = 0 })
        hand("player1", HEAL, FILLER)
        local got = cast("player1", HEAL, { "ally" })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.is_true(d.context.cancel_on_no == true, "a No cancels the cast")
        State.resolve_decision("decline")
        assert.is_false(got[1] and got[1].valid)
        assert.are.equal(0, State.players.player1.echo)
        assert.are.same({ HEAL, FILLER }, State.players.player1.hand)
        assert.are.equal(0, #State.players.player1.discard)
        assert.are.equal(4, State.units.ally.health)
    end)

    it("A4. the reactive scan offers a reaction only Syphon makes affordable", function()
        board({ echo = 0 })
        card_unit("w", "player1", { 10, 1, 5 }, RAIDER, { health = 4 })
        card_unit("w2", "player1", { 10, 1, 8 }, RAIDER, { health = 5 })
        hand("player1", POD, FILLER)
        Combat.apply_damage("w", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", pending_type(), "offered at 0 echo")
    end)

    it("A5. accept then a refusal later in the seam: the accepted discard is never made", function()
        harvest_fixture()
        board({ echo = 0 })
        hand("player1", HEAL, FILLER, DROWN)
        -- Healing Light 2: Syphon -2 is enough. Accept Syphon with the Harvest card, then nothing else is
        -- offered (the price is 0). The control path: accept Syphon with FILLER, the cast pays.
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal("Syphon", State.pending_decision.context.source)
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(1, count(State.players.player1.discard, FILLER))

        -- Unmake 5 at 1 echo: Syphon -2 and Harvest -2 are both needed. Accept Syphon, then decline Harvest:
        -- the cast is cancelled and the card Syphon took stays in hand.
        reset_all()
        harvest_fixture()
        board({ echo = 1 })
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE, FILLER, DROWN)
        local got2 = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("Syphon", State.pending_decision.context.source)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal("Harvest", State.pending_decision.context.source)
        assert.is_true(State.pending_decision.context.cancel_on_no == true)
        State.resolve_decision("decline")
        assert.is_false(got2[1] and got2[1].valid)
        assert.are.same({ UNMAKE, FILLER, DROWN }, State.players.player1.hand, "nothing discarded")
        assert.are.equal(0, #State.players.player1.discard)
        assert.are.equal(1, State.players.player1.echo)
    end)
end)

describe("S204 Harvest: accept, then Soul Sacrifice's Cancel cast", function()
    it("A6. the accepted Harvest discard is not made when the payment is cancelled (Griza active)", function()
        harvest_fixture()
        card_unit("griza", "player1", { 0, 1, 0 }, "Griza, Lingering Wound")
        card_unit("tgt", "player2", { -3, 1, 0 })
        State.players.player1.echo = 0
        activate("griza")
        hand("player1", UNMAKE, DROWN)
        local got = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("Harvest", State.pending_decision.context.source)
        State.resolve_decision({ card_name = DROWN })
        assert.are.equal("soul_sacrifice", pending_type())
        assert.are.equal(3, State.pending_decision.context.cost, "5 - 2")
        State.resolve_decision({ sacrifice = false })
        assert.is_false(got[1] and got[1].valid)
        -- catches: the discard made at the Yes, or by a commit on an unpaid cast
        assert.are.same({ UNMAKE, DROWN }, State.players.player1.hand)
        assert.are.equal(0, #State.players.player1.discard)
    end)

    it("A6b. control: Soul Sacrifice Yes pays the reduced 3 in health and the Harvest card is discarded", function()
        harvest_fixture()
        card_unit("griza", "player1", { 0, 1, 0 }, "Griza, Lingering Wound")
        card_unit("tgt", "player2", { -3, 1, 0 })
        State.players.player1.echo = 0
        activate("griza")
        local hp = State.units.griza.health
        hand("player1", UNMAKE, DROWN)
        local got = cast("player1", UNMAKE, { "tgt" })
        State.resolve_decision({ card_name = DROWN })
        State.resolve_decision({ sacrifice = true })
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(hp - 3, State.units.griza.health)
        assert.are.equal(1, count(State.players.player1.discard, DROWN))
    end)
end)

-- =========================================================================
describe("S204 Syphon: with the other price modifiers", function()
    it("M1. Disruptor first: Healing Light 2 + 3 = 5, Syphon brings it to 3", function()
        board()
        card_unit("brg", "player2", { 4.4, 1, 0 })
        local ok, why = EffectRegistry.equip_attachment("brg", CHARM)
        assert.is_true(ok == true, tostring(why))
        hand("player1", HEAL, FILLER)
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal(5, State.pending_decision.context.cost)
        assert.are.equal(3, State.pending_decision.context.reduced_cost)
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("M2. Catalyst then Syphon: Unmake 5 -> 3 (Catalyst) -> 1 (Syphon), Catalyst asked first", function()
        board()
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE, FILLER)
        local seen = recorder()
        local got = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("catalyst", pending_type())
        State.resolve_decision({ exhaust = true })
        assert.are.equal("optional_discard", pending_type())
        assert.are.equal(3, State.pending_decision.context.cost)
        assert.are.equal(1, State.pending_decision.context.reduced_cost)
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(9, State.players.player1.echo)
        assert.is_true(State.units.acc.exhausted == true)
        assert.are.equal("catalyst", seen[1].type)
        assert.are.equal("optional_discard", seen[2].type)
    end)

    it("M3. Arcane comes off first; Syphon floors at 0 (Healing Light 2 - 1 = 1, then 0)", function()
        board()
        Terrain.get_terrain_with_skill = function(uid, skill)
            if uid == "kr" and skill == "Arcane" then
                return { card_name = "Starcast Halls" }
            end
            return nil
        end
        hand("player1", HEAL, FILLER)
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal(1, State.pending_decision.context.cost)
        assert.are.equal(0, State.pending_decision.context.reduced_cost)
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(10, State.players.player1.echo)
    end)

    it("M4. a price already at 0 after Catalyst raises no Syphon offer", function()
        board()
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        hand("player1", HEAL, FILLER)
        local seen = recorder()
        cast("player1", HEAL, { "ally" })
        State.resolve_decision({ exhaust = true })
        assert.are.equal(0, count_type(seen, "optional_discard"))
        assert.are.equal(1, count(State.players.player1.hand, FILLER))
    end)
end)

-- =========================================================================
describe("S204 Harvest (fixture: Drown in Oblivion with harvest = 2)", function()
    it("H1. one copy, no Ka'Raa: Harvest offers the copy itself; a Yes discards it, the spell costs 2 less", function()
        harvest_fixture()
        board({ no_activate = true })
        card_unit("act", "player1", { 0, 1, -4 })
        activate("act")
        hand("player1", HEAL, DROWN)
        local got = cast("player1", HEAL, { "ally" })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.equal("Harvest", d.context.source)
        assert.are.same({ DROWN }, d.context.candidates)
        assert.are.equal(0, d.context.reduced_cost)
        State.resolve_decision({ card_name = DROWN })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.discard, DROWN))
        assert.is_true(chat_has("[Harvest]"))
    end)

    it("H2. two copies: each is its own offer (Unmake 5 -> 3 -> 1)", function()
        harvest_fixture()
        board({ no_activate = true })
        card_unit("act", "player1", { 0, 1, -4 })
        activate("act")
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE, DROWN, DROWN)
        local seen = recorder()
        local got = cast("player1", UNMAKE, { "tgt" })
        State.resolve_decision({ card_name = DROWN })
        assert.are.equal("optional_discard", pending_type())
        assert.are.equal(3, State.pending_decision.context.cost)
        State.resolve_decision({ card_name = DROWN })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(2, count_type(seen, "optional_discard", "Harvest"))
        assert.are.equal(9, State.players.player1.echo)
        assert.are.equal(2, count(State.players.player1.discard, DROWN))
    end)

    it("H3. a Harvest card is not offered for itself; its second copy is", function()
        harvest_fixture()
        board()
        hand("player1", DROWN)
        local seen = recorder()
        local got = cast("player1", DROWN, {})
        assert.are.equal(0, count_type(seen, "optional_discard", "Harvest"))
        assert.is_true(got[1] and got[1].valid)

        reset_all()
        harvest_fixture()
        board({ no_activate = true })
        card_unit("act", "player1", { 0, 1, -4 })
        activate("act")
        hand("player1", DROWN, DROWN)
        local seen2 = recorder()
        cast("player1", DROWN, {})
        assert.are.equal("Harvest", State.pending_decision.context.source)
        State.resolve_decision({ card_name = DROWN })
        assert.are.equal(1, count_type(seen2, "optional_discard", "Harvest"))
        assert.are.equal(10, State.players.player1.echo)
    end)

    it(
        "H4. Syphon and Harvest combine; Syphon asked first; Syphon taking the Harvest card removes that offer",
        function()
            harvest_fixture()
            board()
            card_unit("tgt", "player2", { -3, 1, 0 })
            hand("player1", UNMAKE, FILLER, DROWN)
            local got = cast("player1", UNMAKE, { "tgt" })
            assert.are.equal("Syphon", State.pending_decision.context.source)
            assert.are.same({ FILLER, DROWN }, State.pending_decision.context.candidates)
            State.resolve_decision({ card_name = FILLER })
            assert.are.equal("Harvest", State.pending_decision.context.source)
            State.resolve_decision({ card_name = DROWN })
            assert.is_true(got[1] and got[1].valid)
            assert.are.equal(9, State.players.player1.echo, "5 - 2 - 2 = 1")

            reset_all()
            harvest_fixture()
            board()
            card_unit("tgt", "player2", { -3, 1, 0 })
            hand("player1", UNMAKE, DROWN)
            local seen = recorder()
            local got2 = cast("player1", UNMAKE, { "tgt" })
            State.resolve_decision({ card_name = DROWN })
            assert.is_true(got2[1] and got2[1].valid)
            assert.are.equal(0, count_type(seen, "optional_discard", "Harvest"), "the Harvest card is gone")
            assert.are.equal(7, State.players.player1.echo)
        end
    )

    it("H6. a Harvest copy that left the hand while an earlier offer was up is not offered", function()
        harvest_fixture()
        board({ no_activate = true })
        card_unit("act", "player1", { 0, 1, -4 })
        activate("act")
        card_unit("tgt", "player2", { -3, 1, 0 })
        hand("player1", UNMAKE, DROWN, DROWN)
        local seen = recorder()
        local got = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("Harvest", State.pending_decision.context.source)
        -- one copy leaves the hand under the open prompt (e.g. a stale physical sync)
        table.remove(State.players.player1.hand, 3)
        State.resolve_decision({ card_name = DROWN })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(1, count_type(seen, "optional_discard", "Harvest"), "the second copy is gone")
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("H7. Liastrum Decimation's X range counts Syphon (X up to 2 at 0 echo)", function()
        board({ echo = 0 })
        hand("player1", "Liastrum Decimation", FILLER)
        assert.are.equal(2, PackSpellsA.ld_max_x("player1"))
        State.players.player1.hand = { "Liastrum Decimation" }
        assert.are.equal(0, PackSpellsA.ld_max_x("player1"))
    end)

    it("H5. the affordability reading counts Syphon and every Harvest copy", function()
        harvest_fixture()
        board({ echo = 1 })
        hand("player1", UNMAKE, FILLER, DROWN)
        assert.are.equal(1, Spells.catalyst_min_cost("player1", 5, UNMAKE))
        -- only the Harvest card to discard: Syphon or Harvest, not both
        State.players.player1.hand = { UNMAKE, DROWN }
        assert.are.equal(3, Spells.catalyst_min_cost("player1", 5, UNMAKE))
    end)
end)

-- =========================================================================
describe("S204 Syphon: the legacy doors Catalyst reaches (Liastrum Transmuter, Runefold Acquisition)", function()
    local BALANCE = "Enforce Balance" -- swift 3, no target

    it("L1. Transmuter (3 - 2 = 1) at 0 echo: playable only through Syphon; a discard casts it for 0", function()
        board({ echo = 0 })
        Legacies._register_liastrum_transmuter("player1")
        hand("player1", BALANCE, FILLER)
        State.players.player2.hand = { HEAL, HEAL, HEAL, HEAL, HEAL }
        Events.fire("on_unit_defeated", { unit_id = "far", owner = "player2", killer_owner = "player1" })
        -- catches: find_playable not counting Syphon (the card's name not passed)
        assert.are.equal("liastrum_transmuter", pending_type())
        assert.are.same({ BALANCE }, State.pending_decision.context.playable)
        State.resolve_decision({ card_name = BALANCE })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.equal(1, d.context.cost)
        assert.are.same({ FILLER }, d.context.candidates, "the Transmuter's spell is set aside")
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(0, count(State.players.player1.hand, BALANCE), "cast")
        assert.are.equal(1, count(State.players.player1.discard, FILLER))
        assert.are.equal(0, State.players.player1.echo)
    end)

    local function runefold(echo, in_hand)
        Legacies.register("player1", "Runefold Acquisition")
        board({ echo = echo })
        for _, c in ipairs(in_hand) do
            hand("player1", c)
        end
        table.insert(State.players.player1.discard, HEAL)
        Phases._prompt_runefold_pick("kr")
        assert.are.equal("runefold_pick", pending_type(), "fixture: the Runefold picker")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "ally" })
    end

    it("L2. Runefold (2 + 1) at 1 echo: reachable only through Syphon; Syphon comes off the 2, then +1", function()
        runefold(1, { FILLER })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.equal(2, d.context.cost, "offered on the spell's own cost")
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(0, State.players.player1.echo, "max(0, 2 - 2) + 1")
        assert.are.equal(9, State.units.ally.health, "the spell resolved")
        assert.are.equal(1, count(State.players.player1.discard, FILLER))
    end)

    it("L3. Runefold plays from the discard: a copy of the same spell in hand is a discard, not set aside", function()
        runefold(10, { HEAL })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.same({ HEAL }, d.context.candidates)
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(0, count(State.players.player1.hand, HEAL))
        assert.are.equal(9, State.players.player1.echo, "max(0, 2 - 2) + 1")
    end)
end)

-- =========================================================================
describe("S204 Syphon: reload at the offer (Flow class B)", function()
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
            local key = "S204SYJSON#" .. n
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

    it("R1. a reload at the offer loses the cast: nothing spent, nothing discarded, one notice", function()
        board()
        hand("player1", HEAL, FILLER)
        cast("player1", HEAL, { "ally" })
        assert.are.equal("optional_discard", pending_type())
        assert.are.equal("B", Flow.CLASS.optional_discard)
        local saved = onSave()
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.hand, HEAL))
        assert.are.equal(1, count(State.players.player1.hand, FILLER))
        assert.are.equal(0, #State.players.player1.discard)
        assert.is_true(chat_has("spell cast was abandoned"), table.concat(said, "\n"))
    end)
end)
