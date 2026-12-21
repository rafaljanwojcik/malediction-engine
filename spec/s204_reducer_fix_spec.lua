-- S204 fix round (Nar'Tak stage 7): the Syphon / Harvest reducers -- the review's findings F1-F6.
--
--   F1  a card the spell itself needs from the hand (a `card_name` slot with `source = "hand"`: Chaotic Bargain's
--       discard, the unit Dimension Breach / Answer the Call play, Decree of Valcaris's replacement, Deadly Bargain's
--       Spirit) cannot also be the Syphon / Harvest discard (builder's ruling). The doors pass the cast's answers as a
--       reserved multiset (Spells.hand_reserved); before the answers are known the affordability readers keep one
--       more free card per own-hand slot the seat cannot skip (Spells.hand_slot_need).
--   F2  Liastrum Transmuter and Runefold Acquisition make the accepted reducers when the cast they front is PAID
--       (Spells.commit_at_payment), not after it resolves, and never on a refusal or a cancel.
--   F3  a driven bot seat's price counts a discard only for a cast it would be asked about
--       (Spells.discards_offered_to -- the offer's own gate).
--   F4  Discharge Spell: a refused die gives the discarded spell back.
--   F6  cover for single terms of the seam (each example names the term it pins).
--
-- Every unit is a REAL CARD_DB row. Drown in Oblivion carries a HARVEST FIXTURE where named (written before Warana,
-- stage 11, was supported); the swift-door example gives it a hand slot (SLOT FIXTURE). Both are restored after each
-- example.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local KARAA = "Ka'Raa, Eyes of Avakra" -- Syphon 2, Discharge Spell 2
local RAIDER = "Boneclaw Raider" -- elite unit
local ACC = "Liastrum Accumulator" -- Catalyst 2
local HEAL = "Healing Light" -- channel 2
local UNMAKE = "Unmake" -- channel 5
local DROWN = "Drown in Oblivion" -- swift 2
local POD = "Price of Devotion" -- swift 2, reaction
local CB = "Chaotic Bargain" -- channel 2: roll; odd -> discard a card (slot 2, hand) and draw
local DB = "Dimension Breach" -- channel 4: play a unit from hand (slot 1)
local ATC = "Answer the Call" -- channel 2: play a unit from hand (slot 1)
local DECREE = "Decree of Valcaris" -- channel 6: slot 2, a unit from hand
local DBARG = "Deadly Bargain" -- channel 2: slot 3, a Spirit from hand (decline_skips)
local BALANCE = "Enforce Balance" -- swift 3, no target
local FILLER = "Tarok Beast" -- a basic unit card, echo 2
local SPIRIT = "Umberland Shade" -- a basic Spirit unit card

local saved_print, saved_drown, saved_can_play, saved_pod_slots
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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.terrain_pieces = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local function copy(t)
    local o = {}
    for k, v in pairs(t) do
        o[k] = v
    end
    return o
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    saved_print = _G.printToAll
    saved_drown = copy(Spells.DEFINITIONS[DROWN])
    saved_can_play = Spells.can_play_spell
    saved_pod_slots = copy(Spells.DEFINITIONS[POD].target_slots)
    said = {}
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = saved_print
    Spells.can_play_spell = saved_can_play
    for k in pairs(Spells.DEFINITIONS[DROWN]) do
        Spells.DEFINITIONS[DROWN][k] = nil
    end
    for k, v in pairs(saved_drown) do
        Spells.DEFINITIONS[DROWN][k] = v
    end
    Spells.DEFINITIONS[POD].target_slots = saved_pod_slots
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bridge._pending_spell_drop = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name, health)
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
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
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

local function count_type(seen, ty)
    local n = 0
    for _, d in ipairs(seen) do
        if d.type == ty then
            n = n + 1
        end
    end
    return n
end

local function chat_has(needle)
    for _, l in ipairs(said) do
        if l:find(needle, 1, true) then
            return true
        end
    end
    return false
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

---Red's Ka'Raa `kr` at the origin (activated unless `no_activate`), a damaged Red ally `ally` beside it, a Blue
---unit far off. Red has `echo` echo.
local function board(echo, no_activate)
    card_unit("kr", "player1", { 0, 1, 0 }, KARAA)
    card_unit("ally", "player1", { 0, 1, 3 }, RAIDER, 4)
    card_unit("far", "player2", { -20, 1, -20 })
    State.players.player1.echo = echo
    State.players.player2.echo = 10
    if not no_activate then
        activate("kr")
    end
end

local function harvest_fixture(n)
    -- HARVEST FIXTURE (see the header): restored in after_each.
    Spells.DEFINITIONS[DROWN].harvest = n or 2
end

---Refuse every cast of `name` from now on (a gate moving between the offer and the nested cast).
local function refuse_casts_of(name)
    local orig = saved_can_play
    Spells.can_play_spell = function(pk, n, ...)
        if n == name then
            return { valid = false, reason = "refused by the example" }
        end
        return orig(pk, n, ...)
    end
end

-- =========================================================================
describe("S204 fix F1 -- the cast's own hand cards are never its discount's discard", function()
    it(
        "F1-0. Spells.hand_reserved reads the caster's hand slots; Spells.hand_slot_need counts the unskippable",
        function()
            assert.are.same({ FILLER }, Spells.hand_reserved("player1", CB, { 3, FILLER }))
            assert.are.same({}, Spells.hand_reserved("player1", CB, { 4 }), "an even roll asks nothing")
            assert.are.same({ FILLER }, Spells.hand_reserved("player1", DB, { FILLER, { 5, 1, 5 } }))
            assert.are.same({ FILLER }, Spells.hand_reserved("player1", DECREE, { "ally", FILLER }))
            assert.are.same({ SPIRIT }, Spells.hand_reserved("player1", DBARG, { "ally", "", SPIRIT }))
            assert.are.same({}, Spells.hand_reserved("player1", DBARG, { "ally", "", "" }), "a skipped slot is no card")
            assert.are.same({}, Spells.hand_reserved("player1", "Mind Harvest", { FILLER }), "the opponent's hand")
            assert.are.same({}, Spells.hand_reserved("player1", HEAL, { "ally" }))
            assert.are.equal(1, Spells.hand_slot_need(CB))
            assert.are.equal(1, Spells.hand_slot_need(DB))
            assert.are.equal(1, Spells.hand_slot_need(DECREE))
            assert.are.equal(0, Spells.hand_slot_need(DBARG), "the Spirit slot may be skipped")
            assert.are.equal(0, Spells.hand_slot_need("Mind Harvest"))
            assert.are.equal(0, Spells.hand_slot_need(HEAL))
        end
    )

    it("F1-1. Chaotic Bargain at 0 echo: one other card is not enough (it is the bargain's own discard)", function()
        board(0)
        State.players.player1.hand = { CB, FILLER }
        assert.are.equal(2, Spells.catalyst_min_cost("player1", 2, CB))
        assert.is_false(Spells.can_play_spell("player1", CB).valid)
        local seen = recorder()
        local got = cast("player1", CB, { 3, FILLER })
        assert.is_false(got[1] and got[1].valid)
        assert.are.equal(0, count_type(seen, "optional_discard"))
        assert.are.same({ CB, FILLER }, State.players.player1.hand)
        -- with a second card it is: the walk's card and the discount's card are two cards
        State.players.player1.hand = { CB, FILLER, UNMAKE }
        assert.are.equal(0, Spells.catalyst_min_cost("player1", 2, CB))
        assert.is_true(Spells.can_play_spell("player1", CB).valid)
    end)

    it("F1-2. Chaotic Bargain odd: Syphon offers only the OTHER card; both are discarded, one card drawn", function()
        board(0)
        State.players.player1.hand = { CB, FILLER, UNMAKE }
        State.players.player1.deck = { HEAL, HEAL, HEAL }
        local got = cast("player1", CB, { 3, FILLER })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.same({ UNMAKE }, d.context.candidates, "the bargain's own discard is not on offer")
        State.resolve_decision({ card_name = UNMAKE })
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(1, count(State.players.player1.discard, UNMAKE))
        assert.are.equal(1, count(State.players.player1.discard, FILLER))
        assert.are.equal(1, count(State.players.player1.discard, CB))
        assert.are.same({ HEAL }, State.players.player1.hand, "the bargain resolved: one card drawn")
        assert.is_false(chat_has("unresolved"), table.concat(said, "\n"))
        assert.are.equal(0, State.players.player1.echo)
    end)

    it("F1-3. a duplicate: two copies of the walk's card, one reserved -- the other IS a discard", function()
        board(0)
        State.players.player1.hand = { CB, FILLER, FILLER }
        State.players.player1.deck = { HEAL, HEAL, HEAL }
        local got = cast("player1", CB, { 3, FILLER })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.same({ FILLER }, d.context.candidates)
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(2, count(State.players.player1.discard, FILLER))
        assert.are.same({ HEAL }, State.players.player1.hand)
    end)

    it(
        "F1-4. Dimension Breach: the unit's picker counts Syphon with the unit itself reserved; the offer skips it",
        function()
            board(4)
            local slot = Spells.DEFINITIONS[DB].target_slots[1]
            State.players.player1.hand = { DB, FILLER, HEAL }
            -- 4 echo: the spell 4 - 2 (Syphon on Healing Light) = 2, the unit 2
            assert.is_true(slot.card_filter(CARD_DB[FILLER], FILLER, {}, nil, "player1"))
            State.players.player1.hand = { DB, FILLER }
            assert.is_false(
                slot.card_filter(CARD_DB[FILLER], FILLER, {}, nil, "player1"),
                "the unit is not its own discard"
            )
            State.players.player1.hand = { DB, FILLER, HEAL }
            local got = cast("player1", DB, { FILLER, { 5, 1, 5 } })
            local d = State.pending_decision
            assert.are.equal("optional_discard", d and d.type)
            assert.are.same({ HEAL }, d.context.candidates)
            assert.is_true(d.context.cancel_on_no == true, "the unit's echo needs the discount")
            State.resolve_decision({ card_name = HEAL })
            assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
            assert.are.equal(1, count(State.players.player1.discard, HEAL))
            assert.are.equal(0, count(State.players.player1.hand, FILLER), "the unit was played")
            assert.are.equal(0, count(State.players.player1.discard, FILLER))
            assert.are.equal(0, State.players.player1.echo, "4 - (4 - 2) - 2")
        end
    )

    it("F1-5. Answer the Call: the same picker rule, and the offer skips the unit", function()
        board(2)
        local slot = Spells.DEFINITIONS[ATC].target_slots[1]
        State.players.player1.hand = { ATC, FILLER, HEAL }
        assert.is_true(slot.card_filter(CARD_DB[FILLER], FILLER, {}, nil, "player1"))
        State.players.player1.hand = { ATC, FILLER }
        assert.is_false(slot.card_filter(CARD_DB[FILLER], FILLER, {}, nil, "player1"))
        State.players.player1.hand = { ATC, FILLER, HEAL }
        local got = cast("player1", ATC, { FILLER, "ally", { 0, 1, 4.6 } })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.same({ HEAL }, d.context.candidates)
        State.resolve_decision("decline")
        assert.is_false(got[1] and got[1].valid, "a No the echo cannot cover cancels")
        assert.are.same({ ATC, FILLER, HEAL }, State.players.player1.hand)
    end)

    it("F1-6. Decree of Valcaris: affordable only with a card besides the replacement; the offer skips it", function()
        board(4)
        State.players.player1.hand = { DECREE, FILLER }
        assert.is_false(Spells.can_play_spell("player1", DECREE).valid)
        State.players.player1.hand = { DECREE, FILLER, HEAL }
        assert.is_true(Spells.can_play_spell("player1", DECREE).valid)
        local got = cast("player1", DECREE, { "ally", FILLER })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.same({ HEAL }, d.context.candidates)
        State.resolve_decision("decline")
        assert.is_false(got[1] and got[1].valid)
        assert.are.same({ DECREE, FILLER, HEAL }, State.players.player1.hand)
    end)

    it("F1-7. Deadly Bargain: a skippable Spirit slot reserves nothing until it is answered", function()
        -- S266 (owner ruling 2026-12-18, R-17): the Spirit now costs its echo
        -- (3 for Umberland Shade, reserved at the seam), so the seat holds
        -- exactly that: the spell itself must still come down to 0 through
        -- Syphon's discard for the cast to go through.
        board(3)
        State.players.player1.hand = { DBARG, SPIRIT }
        assert.are.equal(0, Spells.catalyst_min_cost("player1", 2, DBARG), "the Spirit may be left in hand")
        local seen = recorder()
        local got = cast("player1", DBARG, { "ally", "", SPIRIT })
        assert.are.equal(0, count_type(seen, "optional_discard"), "the answered Spirit is not a discard")
        assert.is_false(got[1] and got[1].valid)
        assert.are.equal("insufficient echo", got[1] and got[1].reason)
        assert.are.same({ DBARG, SPIRIT }, State.players.player1.hand)

        State.players.player1.hand = { DBARG, SPIRIT, HEAL }
        cast("player1", DBARG, { "ally", "", SPIRIT })
        assert.are.equal("optional_discard", pending_type())
        assert.are.same({ HEAL }, State.pending_decision.context.candidates)
    end)

    it(
        "F1-8. the proactive swift door passes the answers too (SLOT FIXTURE: Drown in Oblivion with a hand slot)",
        function()
            board(0)
            Spells.DEFINITIONS[DROWN].target_slots = { { kind = "card_name", source = "hand", prompt = "fixture" } }
            State.players.player1.hand = { DROWN, FILLER, HEAL }
            local got = cast("player1", DROWN, { FILLER })
            local d = State.pending_decision
            assert.are.equal("optional_discard", d and d.type)
            assert.are.same({ HEAL }, d.context.candidates)
            State.resolve_decision("decline")
            assert.is_false(got[1] and got[1].valid)
            assert.are.same({ DROWN, FILLER, HEAL }, State.players.player1.hand)
        end
    )

    it(
        "F1-8b. the reactive swift door passes the answers too (SLOT FIXTURE: a 4th, hand slot on Price of Devotion)",
        function()
            board(0)
            local slots = copy(saved_pod_slots)
            table.insert(slots, { kind = "card_name", source = "hand", prompt = "fixture" })
            Spells.DEFINITIONS[POD].target_slots = slots
            card_unit("w", "player1", { 10, 1, 5 }, RAIDER, 4)
            card_unit("w2", "player1", { 10, 1, 8 }, RAIDER, 5)
            State.players.player1.hand = { POD, FILLER, HEAL }
            Combat.apply_damage("w", 9, { source = "spell" }, function() end)
            assert.are.equal("swift_reaction", pending_type())
            State.resolve_decision({ card_name = POD, targets = { "w", "w2", 4, FILLER } })
            local d = State.pending_decision
            assert.are.equal("optional_discard", d and d.type)
            assert.are.same({ HEAL }, d.context.candidates)
        end
    )

    local function runefold_cb(echo, in_hand)
        Legacies.register("player1", "Runefold Acquisition")
        board(echo)
        State.players.player1.hand = in_hand
        State.players.player1.deck = { HEAL, HEAL, HEAL }
        table.insert(State.players.player1.discard, CB)
        Combat._die_override = 3
        Combat._die_override_persist = true
        Phases._prompt_runefold_pick("kr")
        assert.are.equal("runefold_pick", pending_type(), "fixture: the Runefold picker")
        State.resolve_decision({ card_name = CB })
    end

    it(
        "F1-9. the Runefold door: Chaotic Bargain from the discard at 1 echo -- paid first, then roll and discard",
        function()
            -- S276 (owner ruling 2026-12-21, pay before looking): the bargain's die is rolled after the payment, so
            -- its discard is asked after it too; the reducer's discard comes first, from the whole hand, and the
            -- bargain's own discard then takes from what is left.
            runefold_cb(1, { FILLER, UNMAKE })
            local d = State.pending_decision
            assert.are.equal("optional_discard", d and d.type)
            assert.are.same({ FILLER, UNMAKE }, d.context.candidates, "nothing answered before the payment")
            State.resolve_decision({ card_name = UNMAKE })
            assert.are.equal(
                "action_select_spell_slot_card_name",
                pending_type(),
                "the bargain's discard, after the roll"
            )
            State.resolve_decision({ card_name = FILLER })
            assert.are.equal(1, count(State.players.player1.discard, UNMAKE))
            assert.are.equal(1, count(State.players.player1.discard, FILLER))
            assert.are.equal(1, count(State.players.player1.banish, CB), "resolved, then banished")
            assert.are.same({ HEAL }, State.players.player1.hand)
            assert.are.equal(0, State.players.player1.echo, "max(0, 2 - 2) + 1")
            assert.is_false(chat_has("unresolved"), table.concat(said, "\n"))
        end
    )

    it("F1-10. the Liastrum Transmuter door: Decree (6 - 2) at 2 echo -- the replacement is not on offer", function()
        board(2)
        Legacies._register_liastrum_transmuter("player1")
        State.players.player1.hand = { DECREE, FILLER, HEAL }
        Events.fire("on_unit_defeated", { unit_id = "far", owner = "player2", killer_owner = "player1" })
        assert.are.equal("liastrum_transmuter", pending_type())
        assert.are.same({ DECREE, HEAL }, State.pending_decision.context.playable)
        State.resolve_decision({ card_name = DECREE })
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "ally" })
        assert.are.equal("action_select_spell_slot_card_name", pending_type())
        State.resolve_decision({ card_name = FILLER })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.same({ HEAL }, d.context.candidates)
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(1, count(State.players.player1.discard, HEAL))
        assert.are.equal(0, count(State.players.player1.discard, FILLER))
        assert.are.equal(0, State.players.player1.echo)
    end)

    it("F1-11. before the answers, the slot's card is the least useful one (a Harvest card is kept)", function()
        harvest_fixture()
        board(2)
        -- Decree 6: one card goes to the slot; FILLER (no Harvest) is the one set aside, so Syphon (HEAL) and
        -- Harvest (DROWN) both count: 6 - 2 - 2 = 2
        State.players.player1.hand = { DECREE, FILLER, HEAL, DROWN }
        assert.are.equal(2, Spells.catalyst_min_cost("player1", 6, DECREE))
        assert.is_true(Spells.can_play_spell("player1", DECREE).valid)
    end)
end)

-- =========================================================================
describe("S204 fix F2 -- the legacy doors make the reducers at payment", function()
    local function snapshot_hand_at_play()
        local seen = {}
        Events.on("on_spell_played", function(p)
            table.insert(
                seen,
                { hand = copy(State.players[p.player_key].hand), discard = copy(State.players[p.player_key].discard) }
            )
        end, { source_id = "s204_fix_snap" })
        return seen
    end

    local function runefold_heal(echo, in_hand)
        Legacies.register("player1", "Runefold Acquisition")
        board(echo)
        State.players.player1.hand = in_hand
        table.insert(State.players.player1.discard, HEAL)
        Phases._prompt_runefold_pick("kr")
        assert.are.equal("runefold_pick", pending_type(), "fixture: the Runefold picker")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "ally" })
        assert.are.equal("optional_discard", pending_type())
    end

    it(
        "F2-1. Runefold: the Syphon discard is made before the spell is played (on_spell_played sees it gone)",
        function()
            local seen = snapshot_hand_at_play()
            runefold_heal(1, { FILLER })
            State.resolve_decision({ card_name = FILLER })
            assert.are.equal(1, #seen)
            assert.are.equal(0, count(seen[1].hand, FILLER), "out of the hand when the spell starts resolving")
            assert.are.equal(1, count(seen[1].discard, FILLER))
            assert.are.equal(9, State.units.ally.health)
            assert.are.equal(0, State.players.player1.echo)
        end
    )

    it(
        "F2-2. Runefold refused after the answer: nothing discarded, the surcharge refunded, no commit left armed",
        function()
            runefold_heal(10, { FILLER, HEAL })
            refuse_casts_of(HEAL)
            State.resolve_decision({ card_name = FILLER })
            Spells.can_play_spell = saved_can_play
            assert.are.same({ FILLER, HEAL }, State.players.player1.hand, "the promised card stays")
            assert.are.equal(1, count(State.players.player1.discard, HEAL), "the spell went back to the discard")
            assert.are.equal(0, count(State.players.player1.discard, FILLER))
            assert.are.equal(10, State.players.player1.echo)
            -- a later paid cast of the same spell must not run a stale commit
            local got = cast("player1", HEAL, { "ally" })
            assert.are.equal("optional_discard", pending_type())
            State.resolve_decision("decline")
            assert.is_true(got[1] and got[1].valid)
            assert.are.same({ FILLER }, State.players.player1.hand)
            assert.are.equal(0, count(State.players.player1.discard, FILLER))
        end
    )

    local function transmuter(echo, in_hand, spell)
        board(echo)
        Legacies._register_liastrum_transmuter("player1")
        State.players.player1.hand = in_hand
        State.players.player2.hand = { HEAL, HEAL, HEAL, HEAL, HEAL }
        Events.fire("on_unit_defeated", { unit_id = "far", owner = "player2", killer_owner = "player1" })
        assert.are.equal("liastrum_transmuter", pending_type())
        State.resolve_decision({ card_name = spell })
    end

    it("F2-3. Transmuter: the Syphon discard is made before the spell is played", function()
        local seen = snapshot_hand_at_play()
        transmuter(0, { BALANCE, FILLER }, BALANCE)
        assert.are.equal("optional_discard", pending_type())
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(1, #seen)
        assert.are.equal(0, count(seen[1].hand, FILLER))
        assert.are.equal(1, count(seen[1].discard, FILLER))
        assert.are.equal(1, count(State.players.player1.discard, FILLER))
        assert.are.equal(0, State.players.player1.echo)
    end)

    it("F2-4. Transmuter refused after the answer: nothing discarded, the price refunded", function()
        transmuter(10, { BALANCE, FILLER }, BALANCE)
        assert.are.equal("optional_discard", pending_type())
        refuse_casts_of(BALANCE)
        State.resolve_decision({ card_name = FILLER })
        Spells.can_play_spell = saved_can_play
        assert.are.same({ BALANCE, FILLER }, State.players.player1.hand)
        assert.are.equal(0, #State.players.player1.discard)
        assert.are.equal(10, State.players.player1.echo)
        -- a later paid cast of the same spell must not run a stale commit
        State.current_activation._liastrum_used = true
        local got = cast("player1", BALANCE, {})
        assert.are.equal("optional_discard", pending_type())
        State.resolve_decision("decline")
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(0, count(State.players.player1.discard, FILLER))
    end)

    it("F2-5. Transmuter cancelled (Syphon taken, then a Harvest No that cancels): nothing discarded", function()
        harvest_fixture()
        transmuter(0, { UNMAKE, FILLER, DROWN }, UNMAKE)
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "far" })
        assert.are.equal("Syphon", State.pending_decision.context.source)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal("Harvest", State.pending_decision.context.source)
        assert.is_true(State.pending_decision.context.cancel_on_no == true)
        State.resolve_decision("decline")
        assert.are.same({ UNMAKE, FILLER, DROWN }, State.players.player1.hand)
        assert.are.equal(0, #State.players.player1.discard)
        assert.are.equal(0, State.players.player1.echo)
        assert.is_not_nil(State.units.far, "never cast")
    end)

    it("F2-6. a promised card that left the hand before its commit is said, not skipped silently", function()
        board(10)
        State.players.player1.hand = { HEAL, FILLER }
        Spells.offer_cost_reducers("player1", HEAL, 2, true, 0, function(ok, _why, price, commit)
            assert.is_true(ok)
            assert.are.equal(0, price)
            State.players.player1.hand = { HEAL }
            commit()
        end)
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(chat_has("no longer in the hand"), table.concat(said, "\n"))
    end)
end)

-- =========================================================================
describe("S204 fix F3 -- a bot seat's price counts a discard only where it is asked", function()
    local function bot_board(hand_cards)
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        card_unit("al", "player2", { 0, 1, 3 }, RAIDER, 3)
        card_unit("en", "player1", { 30, 1, 0 }, RAIDER)
        State.initiative = "player2"
        activate("kr")
        State.bot_players = { player2 = true }
        State.set_bot_driving(true)
        Bot.set_level("player2", "normal")
        State.players.player2.echo = 0
        State.players.player2.hand = hand_cards
    end

    it("F3-1. a driven bot's swift (never asked): not castable at 0 echo, not listed by Bot.castable_spells", function()
        bot_board({ DROWN, FILLER })
        assert.are.equal(0, Spells.discard_reduction("player2", DROWN))
        assert.is_false(Spells.can_play_spell("player2", DROWN).valid)
        local saved = Bot.echo_reserve
        Bot.echo_reserve = function()
            return 0
        end
        local ok, list = pcall(Bot.castable_spells, "player2", "kr")
        Bot.echo_reserve = saved
        assert.is_true(ok, tostring(list))
        for _, e in ipairs(list) do
            assert.are_not.equal(DROWN, e.card_name)
        end
    end)

    it("F3-2. control: its channel (asked) counts Syphon and is listed (Bot._castable passes the name)", function()
        bot_board({ HEAL, FILLER })
        assert.are.equal(2, Spells.discard_reduction("player2", HEAL))
        assert.is_true(Spells.can_play_spell("player2", HEAL).valid)
        local saved = Bot.echo_reserve
        Bot.echo_reserve = function()
            return 0
        end
        local ok, list = pcall(Bot.castable_spells, "player2", "kr")
        Bot.echo_reserve = saved
        assert.is_true(ok, tostring(list))
        local names = {}
        for _, e in ipairs(list) do
            names[e.card_name] = true
        end
        assert.is_true(names[HEAL] == true, "Healing Light through Syphon")
    end)

    it(
        "F3-3. the doors that never ask a bot price no discard for it (Transmuter / Runefold pass bot_ask = false)",
        function()
            bot_board({ HEAL, FILLER })
            assert.are.equal(2, Spells.catalyst_min_cost("player2", 2, HEAL, { bot_ask = false }))
            assert.are.equal(0, Spells.catalyst_min_cost("player2", 2, HEAL, { bot_ask = true }))
            -- a human seat is unchanged by the flag
            State.bot_players = {}
            assert.are.equal(0, Spells.catalyst_min_cost("player2", 2, HEAL, { bot_ask = false }))
        end
    )

    it("F3-5. Liastrum Transmuter lists nothing for a bot that only Syphon could pay for", function()
        bot_board({ UNMAKE, FILLER })
        State.players.player2.echo = 1
        Legacies._register_liastrum_transmuter("player2")
        local seen = recorder()
        Events.fire("on_unit_defeated", { unit_id = "en", owner = "player1", killer_owner = "player2" })
        assert.are.equal(
            0,
            count_type(seen, "liastrum_transmuter"),
            "Unmake 5 - 2 = 3 > 1 echo (no Syphon at this door)"
        )
        -- control: with 3 echo it is listed
        State.players.player2.echo = 3
        Events.fire("on_unit_defeated", { unit_id = "en", owner = "player1", killer_owner = "player2" })
        assert.are.equal(1, count_type(seen, "liastrum_transmuter"))
    end)

    it("F3-6. Runefold lists nothing for a bot that only Syphon could pay for", function()
        Legacies.register("player2", "Runefold Acquisition")
        bot_board({ FILLER })
        State.players.player2.echo = 1
        State.current_activation._runefold_available = true
        table.insert(State.players.player2.discard, HEAL)
        assert.are.same({}, Legacies.get_runefold_spells("player2"))
        State.players.player2.echo = 3
        assert.are.same({ HEAL }, Legacies.get_runefold_spells("player2"), "control: 2 + 1")
    end)

    it("F3-7. Liastrum Decimation's discounted X range (the Transmuter's) counts no discard for a bot", function()
        bot_board({ "Liastrum Decimation", FILLER })
        assert.are.equal(2, PackSpellsA.ld_max_x("player2", 2))
    end)

    it("F3-4 (B1). a bot seat paying a cast nobody vouches for is never prompted with optional_discard", function()
        bot_board({ POD, FILLER })
        State.players.player2.echo = 10
        local res
        Spells.offer_cost_reducers("player2", POD, 2, true, 0, function(ok, why, price)
            res = { ok = ok, why = why, price = price }
        end)
        assert.is_nil(State.pending_decision, "no prompt for the bot")
        assert.are.same({ ok = true, price = 2 }, { ok = res.ok, price = res.price })
        -- control: the same seat, vouched for (its own channel), is asked
        Spells.offer_cost_reducers("player2", HEAL, 2, true, 0, function() end, { bot_ask = true })
        assert.are.equal("optional_discard", pending_type())
    end)
end)

-- =========================================================================
describe("S204 fix F6 -- single terms of the seam", function()
    it("P4. Syphon's No is 'Decline', not 'Cancel cast', when a Harvest card could still pay", function()
        harvest_fixture()
        board(3)
        card_unit("tgt", "player2", { -3, 1, 0 })
        State.players.player1.hand = { UNMAKE, FILLER, DROWN }
        cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("Syphon", State.pending_decision.context.source)
        assert.is_true(State.pending_decision.context.cancel_on_no == false, "5 - 2 (Harvest) = 3 <= 3")
    end)

    it("P5. Catalyst's No is 'Decline' when the discards could still pay", function()
        board(3)
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        card_unit("tgt", "player2", { -3, 1, 0 })
        State.players.player1.hand = { UNMAKE, FILLER }
        cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("catalyst", pending_type())
        assert.is_true(State.pending_decision.context.cancel_on_no == false, "5 - 2 (Syphon) = 3 <= 3")
    end)

    it("P6. the first Harvest copy's No is 'Decline' when a later copy could still pay", function()
        harvest_fixture()
        board(3, true)
        card_unit("act", "player1", { 0, 1, -4 })
        activate("act")
        card_unit("tgt", "player2", { -3, 1, 0 })
        State.players.player1.hand = { UNMAKE, DROWN, DROWN }
        cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("Harvest", State.pending_decision.context.source)
        assert.is_true(State.pending_decision.context.cancel_on_no == false, "5 - 2 (the other copy) = 3 <= 3")
    end)

    it("F2m. the Harvest floor: no negative price reaches payment (Harvest 3 on a 2-cost spell)", function()
        harvest_fixture(3)
        board(10, true)
        card_unit("act", "player1", { 0, 1, -4 })
        activate("act")
        State.players.player1.hand = { HEAL, DROWN }
        local charged, restore = charged_spy()
        local got = cast("player1", HEAL, { "ally" })
        State.resolve_decision({ card_name = DROWN })
        restore()
        assert.is_true(got[1] and got[1].valid)
        assert.are.same({ 0 }, charged)
        assert.are.equal(10, State.players.player1.echo)
    end)

    it("H2. accept re-validates that the card is still free: a card gone under the prompt declines", function()
        board(10)
        State.players.player1.hand = { HEAL, FILLER, UNMAKE }
        local got = cast("player1", HEAL, { "ally" })
        assert.are.same({ FILLER, UNMAKE }, State.pending_decision.context.candidates)
        table.remove(State.players.player1.hand, 2) -- FILLER leaves the hand
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo, "full price")
        assert.is_false(chat_has("no longer in the hand"))
    end)

    it("H3. accept re-checks that the Syphon unit is still the active unit", function()
        board(10)
        State.players.player1.hand = { HEAL, FILLER }
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal("optional_discard", pending_type())
        State.current_activation.unit_id = "ally" -- Ka'Raa is no longer the active unit
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)
        assert.are.same({ FILLER }, State.players.player1.hand)
    end)

    it("A3. a `_defeating` Syphon unit offers nothing", function()
        board(10)
        State.units.kr._defeating = true
        State.players.player1.hand = { HEAL, FILLER }
        local seen = recorder()
        cast("player1", HEAL, { "ally" })
        assert.are.equal(0, count_type(seen, "optional_discard"))
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("A4. a Syphon unit at 0 health offers nothing", function()
        board(10)
        State.units.kr.health = 0
        State.players.player1.hand = { HEAL, FILLER }
        local seen = recorder()
        cast("player1", HEAL, { "ally" })
        assert.are.equal(0, count_type(seen, "optional_discard"))
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("A2. the OPPONENT's Syphon unit active while I cast: no offer, no widened price", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        card_unit("ally", "player1", { 0, 1, 3 }, RAIDER, 4)
        State.players.player1.echo = 0
        activate("kr")
        State.players.player1.hand = { DROWN, FILLER }
        assert.are.equal(2, Spells.catalyst_min_cost("player1", 2, DROWN))
        State.players.player1.echo = 10
        local seen = recorder()
        cast("player1", DROWN, {})
        assert.are.equal(0, count_type(seen, "optional_discard"))
    end)

    it("N4b. Runefold's price counts a hand copy of the spell itself (it is played from the discard)", function()
        Legacies.register("player1", "Runefold Acquisition")
        board(1)
        State.players.player1.hand = { HEAL }
        table.insert(State.players.player1.discard, HEAL)
        assert.are.same({ HEAL }, Legacies.get_runefold_spells("player1"), "max(0, 2 - 2) + 1 = 1")
        assert.is_true((Legacies.can_play_runefold("player1", HEAL)))
    end)

    it("N5b. Liastrum Decimation's X range under a discount counts Syphon (X up to 4 at 0 echo, discount 2)", function()
        board(0)
        State.players.player1.hand = { "Liastrum Decimation", FILLER }
        assert.are.equal(4, PackSpellsA.ld_max_x("player1", 2))
        State.players.player1.hand = { "Liastrum Decimation" }
        assert.are.equal(2, PackSpellsA.ld_max_x("player1", 2))
    end)

    it("R1. the reducer's discard is a discard: on_card_discarded fires (Cursed Resolve gains 2 echo)", function()
        board(10)
        Legacies._register_cursed_resolve("player1")
        State.players.player1.hand = { HEAL, FILLER }
        local got = cast("player1", HEAL, { "ally" })
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(12, State.players.player1.echo, "0 paid, +2 for the discard")
    end)

    it("R2. the reducer's discard is mirrored on the table (Legacies._mirror_hand_discard)", function()
        board(10)
        State.players.player1.hand = { HEAL, FILLER }
        local mirrored = {}
        local orig = Legacies._mirror_hand_discard
        Legacies._mirror_hand_discard = function(pk, name, src)
            table.insert(mirrored, { pk, name, src })
        end
        cast("player1", HEAL, { "ally" })
        State.resolve_decision({ card_name = FILLER })
        Legacies._mirror_hand_discard = orig
        assert.are.same({ { "player1", FILLER, "Syphon" } }, mirrored)
    end)
end)

-- =========================================================================
describe("S204 fix F4 / F6 -- Discharge Spell", function()
    local function ds_board(hand_cards)
        card_unit("kr", "player1", { 0, 1, 0 }, KARAA)
        card_unit("en", "player2", { 2, 1, 0 })
        State.players.player1.echo = 5
        State.players.player1.hand = hand_cards
        activate("kr")
    end

    it("F4. a refused die returns the discarded spell to the hand (and on the table); the AP comes back", function()
        ds_board({ HEAL, FILLER })
        local back = {}
        local orig = Bridge.move_card_from_discard_to_hand
        Bridge.move_card_from_discard_to_hand = function(pk, name)
            table.insert(back, { pk, name })
            return true
        end
        local res
        APSkills.use_skill("kr", "Discharge Spell", { "en", HEAL }, function(r)
            res = r
        end)
        assert.are.equal("die_roll", pending_type())
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "discarded before the roll")
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused(d)
        Bridge.move_card_from_discard_to_hand = orig
        assert.is_false(res.valid)
        assert.are.equal(1, count(State.players.player1.hand, HEAL), "back in the hand")
        assert.are.equal(0, count(State.players.player1.discard, HEAL))
        assert.are.same({ { "player1", HEAL } }, back)
        assert.are.equal(2, State.current_activation.ap, "the AP is refunded")
    end)

    it("D4. the chosen target is checked BEFORE the discard (another enemy in range, this one not)", function()
        ds_board({ HEAL })
        card_unit("en2", "player2", { 30, 1, 0 })
        local res
        APSkills.use_skill("kr", "Discharge Spell", { "en2", HEAL }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.same({ HEAL }, State.players.player1.hand)
        assert.are.equal(0, #State.players.player1.discard)
    end)

    it("D5. the discard is mirrored on the table", function()
        ds_board({ HEAL })
        Combat._die_override = 15
        Combat._die_override_persist = true
        State._on_pending_decision = function(d)
            if d.type == "concurrent_trigger_order" then
                State.resolve_decision({})
            end
        end
        local mirrored = {}
        local orig = Legacies._mirror_hand_discard
        Legacies._mirror_hand_discard = function(pk, name, src)
            table.insert(mirrored, { pk, name, src })
        end
        APSkills.use_skill("kr", "Discharge Spell", { "en", HEAL }, function() end)
        Legacies._mirror_hand_discard = orig
        assert.are.same({ { "player1", HEAL, "Discharge Spell" } }, mirrored)
    end)
end)
