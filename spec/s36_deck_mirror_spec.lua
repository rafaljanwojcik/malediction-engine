-- S36 / CA-44: deck tutors must keep the LOGICAL deck and the PHYSICAL deck
-- in step.
--
-- Before S40, Bridge.draw_card popped the logical deck[1] and separately called
-- deck_obj.takeObject({top = true}) -- coupled by ORDER and by nothing else, so
-- the moment a resolver removed a card from one side only, every later draw
-- handed the player a different card than the engine recorded. (It takes by
-- NAME since S40; the peeks still read position.) Worse, Bridge.shuffle_deck
-- rebuilds the logical deck FROM the
-- physical one (_resync_logical_deck_from_physical), so a later shuffle RE-MINTS the tutored
-- card while the player is still holding it.
--
-- Measured live 2026-09-07 on a real game: after one logical-only tutor the
-- decks read 29 (logical) / 30 (physical); one Bridge.shuffle_deck later the
-- logical deck was back to 30 with the card still in hand, turning a 3-copy
-- card into 4 copies.
--
-- 🔴 THE TRAP THIS FILE EXISTS TO AVOID. A spec written against a BARE mock
-- deck proves nothing while passing: _resync_logical_deck_from_physical bails
-- in _resync_logical_deck_from_physical when ContainedObjects is missing or empty ("happens
-- in unit tests with bare mock decks"), Bridge.shuffle_deck silently degrades
-- to the logical-only Phases._shuffle_deck, and the divergence under test
-- cannot arise. That is exactly why spec/effects/spells_spec.lua's two Convoke
-- tests -- which assert hand/deck COUNTS only, against no physical deck at all
-- -- never saw CA-44. The fixture below is therefore load-bearing, and the
-- first test in this file asserts the fixture itself is honest.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S36 CA-44: deck tutors and the physical deck", function()
    local deck
    local saved_resolve

    ---A deck object shaped like a REAL TTS Deck rather than a bare mock:
    ---ContainedObjects carrying Nicknames AND GUIDs (take_deck_card_to_hand
    ---matches on the GUID, bridge.lua:2499), a shuffle that genuinely
    ---reorders, and a takeObject that removes the taken row and FIRES
    ---callback_function.
    ---
    ---The shared mock's takeObject ignores its parameters and never fires the
    ---callback (spec/tts_mock.lua:116-118), so any engine path that completes
    ---inside that callback would never complete here. Overridden locally
    ---rather than in tts_mock.lua so this fixture cannot change the behaviour
    ---of the other ~5,400 tests.
    ---@param names string[]
    local shuffles = 0

    local function physical_deck(names)
        local contained = {}
        for i, n in ipairs(names) do
            table.insert(contained, { Nickname = n, GUID = string.format("dkc%03d", i) })
        end
        return _tts_mock.make_object({
            guid = "deck_player1",
            type = "Deck",
            _contained_objects = contained,
            shuffle = function()
                -- A REAL reorder. A no-op shuffle would let an order-agreement
                -- assertion pass by accident. Counted, because "was the
                -- PHYSICAL deck shuffled at all" is the only thing that
                -- separates the fix from the bare logical shuffle once the
                -- take itself succeeds.
                shuffles = shuffles + 1
                local first = table.remove(contained, 1)
                table.insert(contained, first)
            end,
            takeObject = function(params)
                params = params or {}
                local idx
                for i, c in ipairs(contained) do
                    if c.GUID == params.guid then
                        idx = i
                        break
                    end
                end
                if not idx and params.top then
                    idx = 1
                end
                if not idx then
                    return nil
                end
                local row = table.remove(contained, idx)
                local card = _tts_mock.make_object({ guid = row.GUID })
                if params.callback_function then
                    params.callback_function(card)
                end
                return card
            end,
        })
    end

    local function install_deck(names)
        shuffles = 0
        deck = physical_deck(names)
        State.players.player1.deck = {}
        for _, n in ipairs(names) do
            table.insert(State.players.player1.deck, n)
        end
        Bridge._resolve_deck = function(pk)
            if pk == "player1" then
                return deck
            end
            return nil
        end
        return deck
    end

    local function physical_names()
        local out = {}
        local data = deck.getData()
        for _, c in ipairs((data and data.ContainedObjects) or {}) do
            table.insert(out, c.Nickname)
        end
        return out
    end

    local function multiset(list)
        local m = {}
        for _, v in ipairs(list) do
            m[v] = (m[v] or 0) + 1
        end
        return m
    end

    local function count_in(list, name)
        local n = 0
        for _, v in ipairs(list or {}) do
            if v == name then
                n = n + 1
            end
        end
        return n
    end

    local function make_unit(opts)
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    before_each(function()
        saved_resolve = Bridge._resolve_deck
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
    end)

    after_each(function()
        Bridge._resolve_deck = saved_resolve
    end)

    -- =========================================================
    -- The fixture's own honesty check. Runs first on purpose.
    -- =========================================================

    it("fixture is honest: Bridge.shuffle_deck really resyncs from the physical deck", function()
        install_deck({ "Alpha", "Bravo", "Charlie" })
        -- Corrupt the logical deck. A working resync must rebuild it from
        -- ContainedObjects. If this assertion ever fails, the physical half of
        -- the fixture has gone inert and EVERY other assertion in this file is
        -- vacuous -- which is the precise failure mode that hid CA-44.
        State.players.player1.deck = { "WRONG" }
        Bridge.shuffle_deck("player1")
        assert.are.equal(3, #State.players.player1.deck, "resync rebuilt the logical deck from the physical one")
        assert.are.same(
            multiset({ "Alpha", "Bravo", "Charlie" }),
            multiset(State.players.player1.deck),
            "and rebuilt it from the fixture's actual contents"
        )
    end)

    -- =========================================================
    -- Convoke: deck -> hand
    -- =========================================================

    describe("Convoke", function()
        before_each(function()
            _G.CARD_DB["Basic Trooper"] = { card_type = "unit", rank = "basic" }
            install_deck({ "Other", "Basic Trooper", "Another" })
            local uid = make_unit({ unit_id = "s36_convoke_caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Convoke", 10)
        end)

        it("removes the tutored card from the PHYSICAL deck, not only the engine's list", function()
            Spells.play_spell("player1", "Convoke", { "Basic Trooper" })

            assert.are.equal(
                0,
                count_in(physical_names(), "Basic Trooper"),
                "the physical card must leave the deck box -- it is still sitting in it today"
            )
        end)

        it("leaves the engine's deck and the physical deck holding the same cards", function()
            Spells.play_spell("player1", "Convoke", { "Basic Trooper" })

            assert.are.same(
                multiset(State.players.player1.deck),
                multiset(physical_names()),
                "engine deck and physical deck must agree; every later Bridge.draw_card depends on it"
            )
        end)

        it("does not let a later shuffle re-mint the tutored card", function()
            Spells.play_spell("player1", "Convoke", { "Basic Trooper" })

            -- Reachable mid-game through Call Spellbound (skills.lua:2193) and
            -- Call the Fallen (legacies.lua:550/556).
            Bridge.shuffle_deck("player1")

            local copies = count_in(State.players.player1.deck, "Basic Trooper")
                + count_in(State.players.player1.hand, "Basic Trooper")
            assert.are.equal(1, copies, "exactly one copy across deck and hand -- the shuffle must not resurrect it")
        end)

        it("still puts the card in hand", function()
            Spells.play_spell("player1", "Convoke", { "Basic Trooper" })

            assert.are.equal(
                1,
                count_in(State.players.player1.hand, "Basic Trooper"),
                "the spell's actual effect is unchanged by the physical mirror"
            )
        end)
    end)

    -- =========================================================
    -- The two failure shapes are NOT the same and must not be
    -- treated the same. Bridge.shuffle_deck itself makes this
    -- distinction (Bridge.shuffle_deck's three outcomes): no deck object at all
    -- means "there is no physical layer here", which is the
    -- headless case and every spec that predates a physical
    -- fixture; a deck that exists but cannot yield the card is a
    -- real divergence.
    -- =========================================================

    -- =========================================================
    -- Hunter's Sense: peek 3, keep 1 into hand, bottom the rest
    -- =========================================================

    describe("Hunter's Sense", function()
        before_each(function()
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })
            local uid = make_unit({ unit_id = "s36_hs_caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Hunter's Sense", 10)
        end)

        it("takes the KEPT card out of the physical deck", function()
            Spells.play_spell("player1", "Hunter's Sense", { "Bravo" })

            assert.are.equal(1, count_in(State.players.player1.hand, "Bravo"), "kept card reaches the hand")
            assert.are.equal(0, count_in(physical_names(), "Bravo"), "and leaves the deck box")
        end)

        it("leaves the two returned cards physically in the deck", function()
            Spells.play_spell("player1", "Hunter's Sense", { "Bravo" })

            assert.are.same(
                multiset(State.players.player1.deck),
                multiset(physical_names()),
                "the peeked-but-not-kept cards were only reordered, so both sides must still agree"
            )
        end)
    end)

    -- =========================================================
    -- Rippling Potential: TWO cards out of the deck at once.
    -- A per-card take-then-shuffle would resync the second card
    -- back into the deck while it is already in hand -- the very
    -- duplication this fix exists to stop.
    -- =========================================================

    describe("Rippling Potential", function()
        before_each(function()
            -- Load-bearing: the resolver refuses anything that is not a
            -- basic/elite CHANNEL (spells.lua:5986-5995). Without these two
            -- entries it returns early, nothing moves, and an "engine and
            -- table agree" assertion passes trivially -- a test that cannot
            -- fail. Caught exactly that way while writing this file.
            _G.CARD_DB["Alpha"] = { card_type = "channel", rank = "basic", echo_cost = 1 }
            _G.CARD_DB["Charlie"] = { card_type = "channel", rank = "basic", echo_cost = 1 }
            install_deck({ "Alpha", "Bravo", "Charlie", "Delta" })
            local uid = make_unit({ unit_id = "s36_rp_caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Rippling Potential", 10)
        end)

        it("fixture check: the resolver actually ran", function()
            Spells.play_spell("player1", "Rippling Potential", { "Alpha", "Charlie" })

            assert.are.equal(
                0,
                count_in(State.players.player1.deck, "Alpha"),
                "if this fails the resolver bailed early and the assertions below are vacuous"
            )
        end)

        it("takes BOTH named cards out of the physical deck", function()
            Spells.play_spell("player1", "Rippling Potential", { "Alpha", "Charlie" })

            assert.are.equal(0, count_in(physical_names(), "Alpha"), "first card left the deck box")
            assert.are.equal(0, count_in(physical_names(), "Charlie"), "second card left the deck box")
        end)

        it("does not resurrect the second card while it is already in hand", function()
            Spells.play_spell("player1", "Rippling Potential", { "Alpha", "Charlie" })

            assert.are.same(
                multiset(State.players.player1.deck),
                multiset(physical_names()),
                "engine and table agree after a MULTI-card tutor"
            )
        end)
    end)

    -- =========================================================
    -- Phases.shuffle_deck_after_take -- the OTHER half of CA-44.
    --
    -- Some resolvers take the physical card correctly (a deploy
    -- with card_source = "deck") and then run the logical-only
    -- shuffle, which throws the agreement away again. Those need
    -- a shuffle that RECONCILES rather than a mirror that takes:
    -- the take is asynchronous, so at shuffle time the physical
    -- deck may legitimately still hold the card, and the resync
    -- will put it back into the logical deck while its unit is
    -- already on the battlefield.
    -- =========================================================

    describe("Phases.shuffle_deck_after_take", function()
        it("drops the copy the physical resync puts back", function()
            -- The unit has been deployed: the engine's list has already lost
            -- the card, while the physical take has not landed yet.
            install_deck({ "Alpha", "Bravo" })
            State.players.player1.deck = { "Alpha" }

            Phases.shuffle_deck_after_take("player1", "Bravo")

            assert.are.equal(
                0,
                count_in(State.players.player1.deck, "Bravo"),
                "the resync re-added it from the physical deck; the reconcile must take it back out, "
                    .. "or the engine holds a card that is simultaneously a unit on the battlefield"
            )
            assert.are.equal(1, count_in(State.players.player1.deck, "Alpha"), "and leaves the rest alone")
        end)

        -- ⚠️ THIS TEST WAS REWRITTEN AFTER FAILING A MUTATION CHECK, and the
        -- first version is worth recording. It asserted that "Bravo" is absent
        -- from the logical deck after the cast -- which reads like the right
        -- thing and is a GUARD THAT CANNOT GO RED: reverting the fix to the
        -- bare `Phases._shuffle_deck` left it green, because a logical-only
        -- shuffle does not resurrect the card either. Both versions read zero.
        --
        -- The behaviour that actually differs is the REPORT. With the reconcile
        -- in place the resync re-adds the card, the reconcile removes it again,
        -- and the residual -- a physical card the logical deck no longer lists,
        -- which nothing here can repair because the unit is already deployed --
        -- is announced. Without it, the same divergence is silent. So the
        -- announcement is the assertion.
        it("Duplicate shuffles the PHYSICAL deck, not just the engine's list", function()
            _G.CARD_DB["Bravo"] = { card_type = "unit", rank = "basic", echo_cost = 2 }
            install_deck({ "Alpha", "Bravo", "Charlie" })
            local ally = make_unit({ unit_id = "s36_dup_ally", owner = "player1", card_name = "Bravo" })
            local caster = make_unit({ unit_id = "s36_dup_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Duplicate", 10)

            Spells.play_spell("player1", "Duplicate", { ally })

            -- Once the deck-sourced take succeeds, "the card is gone from the
            -- engine's list" is true either way, so it cannot separate the fix
            -- from the bare logical shuffle. What separates them is whether the
            -- real deck on the table was shuffled at all -- which the card text
            -- requires and a logical Fisher-Yates never does.
            assert.is_true(shuffles > 0, "Duplicate must shuffle the real deck; a logical shuffle does not")
            assert.are.equal(
                0,
                count_in(State.players.player1.deck, "Bravo"),
                "and the deployed copy is not left sitting in the deck as well"
            )
        end)

        it("leaves an ordinary shuffle untouched when nothing was taken", function()
            install_deck({ "Alpha", "Bravo" })

            Phases.shuffle_deck_after_take("player1", "Charlie")

            assert.are.same(
                multiset({ "Alpha", "Bravo" }),
                multiset(State.players.player1.deck),
                "a name that was never taken must not be stripped out of the deck"
            )
        end)
    end)

    describe("when there is no physical deck at all", function()
        before_each(function()
            _G.CARD_DB["Basic Trooper"] = { card_type = "unit", rank = "basic" }
            State.players.player1.deck = { "Other", "Basic Trooper", "Another" }
            Bridge._resolve_deck = function()
                return nil
            end
            local uid = make_unit({ unit_id = "s36_convoke_headless", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Convoke", 10)
        end)

        it("still gives the player the card instead of fizzling the spell", function()
            Spells.play_spell("player1", "Convoke", { "Basic Trooper" })

            assert.are.equal(
                1,
                count_in(State.players.player1.hand, "Basic Trooper"),
                "with no physical layer there is nothing to diverge from -- undoing the tutor here would "
                    .. "make the spell a no-op in every headless context and cost the caster its echo for nothing"
            )
            assert.are.equal(2, #State.players.player1.deck, "and the logical deck still lost it")
        end)
    end)

    describe("when the deck exists but does not physically hold the card", function()
        before_each(function()
            _G.CARD_DB["Basic Trooper"] = { card_type = "unit", rank = "basic" }
            install_deck({ "Other", "Another" })
            -- The engine believes it has a card the table does not.
            State.players.player1.deck = { "Other", "Basic Trooper", "Another" }
            local uid = make_unit({ unit_id = "s36_convoke_missing", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Convoke", 10)
        end)

        it("repairs the logical side rather than handing over a card the table does not have", function()
            Spells.play_spell("player1", "Convoke", { "Basic Trooper" })

            assert.are.equal(
                0,
                count_in(State.players.player1.hand, "Basic Trooper"),
                "a card the physical deck cannot supply must not reach the hand"
            )
            -- NOT "it goes back to the deck". The repair does put it back, and
            -- then the resync rebuilds the logical deck from a physical deck
            -- that genuinely does not hold it -- so the card leaves the engine
            -- entirely. That is the correct outcome, and the invariant worth
            -- pinning is the AGREEMENT, not any particular resting place: the
            -- engine's belief that it owned this card was the thing that was
            -- wrong.
            assert.are.same(
                multiset(State.players.player1.deck),
                multiset(physical_names()),
                "engine and table agree afterwards, which is the whole point"
            )
        end)
    end)
end)
