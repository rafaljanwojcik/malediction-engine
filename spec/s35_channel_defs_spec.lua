-- S35 Stage C: the eight base-set channel def migrations that ride the Stage B
-- walk capabilities (A1-A4), plus the seven resolver edits that make the
-- resolvers agree with what their new pickers can now collect.
--
-- THE CARDS AND WHAT EACH GAINS:
--   * Hunter's Sense / Choice of Brutality (G1) -- peek-source card_name slots
--     (A2), and a HARDENED resolver: the answer is validated against the
--     resolver's own re-peek BEFORE any table.remove, refused loudly
--     otherwise. Today a scripted bogus keep silently mis-files cards (HS
--     bottoms-and-shuffles all three unkept; CoB banishes BOTH).
--   * Rewrite Destiny (G2) -- ONE composite mode slot over the peeked top-2
--     (5-value frozen vocabulary for 2 cards, top/bottom for 1), and a
--     resolver REWRITE: validate-before-remove with a total placement per
--     legal value. The legacy nested-pair answer shape is no longer accepted
--     and touches NOTHING.
--   * Consume Carcass (G3) -- mode slot whose VALUES are player keys
--     (pk-relative labels via A1), card_name over the chosen discard, ally.
--     Resolver reads reordered OWNER-FIRST.
--   * Nature's Wrath (G4) -- card_name slot enumerating State.terrain_pieces
--     (value = guid). Resolver unchanged.
--   * Answer the Call (G6) -- hand card_name (unit/seeker + echo
--     affordability), engaged-ally unit slot, ANCHORED position slot with the
--     reinforcement-range filter AND the resolver-side mirror of that same
--     check before the echo deduction. (S58 / CA-21: the metric is RIM-TO-RIM
--     <= Config.REINFORCEMENT_RANGE + 0.001, not centre, and the point may not
--     overlap a model -- spec/s58_ca21_reinforcement_spec.lua; the fixtures
--     here moved to 2.2" centre accordingly.)
--   * Chaotic Bargain (G6) -- the S34 roll kind; slot 2 fn-skips on even and
--     is fn-mandatory on odd (A3). Resolver REWRITE: the roll arrives as
--     targets[1] (a non-number is refused loudly); the internal
--     Combat.roll_die is gone.
--   * Deadly Bargain (G6) -- basic/elite candidate_filter on the banished
--     ally; two optional decline_skips card_name slots with "" skip_values
--     (arity-stable); resolver gains the missing unit/seeker + Spirit-subtype
--     check before the replacement deploy.
--
-- B-R3 (Stage B review carry-in), pinned here on every hand-sourced slot this
-- stage ships: the walk enumerates the LOGICAL hand, which still holds the
-- card being cast, so a hand-sourced slot with no type constraint can offer
-- the spell to itself. Chaotic Bargain closes it with an explicit card_filter;
-- Answer the Call and Deadly Bargain close it via their unit/seeker filters
-- (verified by exact option lists, not assumed).
--
-- HOW THE WALK IS DRIVEN: through Phases._action_spell -- the real cast door
-- -- answering each pending decision the way a seat click would
-- (State.resolve_decision), exactly as spec/s35_walk_capabilities_spec.lua and
-- spec/s34_position_defs_spec.lua established. Scripted-array resolver pins
-- call Spells.play_spell directly, which is the exact seam a driver or Stage
-- 3's bot uses. Option and candidate lists are asserted EXACTLY (missing
-- entries AND extras) -- a picker enumerating the wrong pile paints a
-- perfectly plausible non-empty list.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("terrain")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("phases")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S35 channel def migrations (Stage C)", function()
    ---Every printToAll message, in order.
    local said
    ---Every Spells.play_spell dispatch, once `capture_casts` is armed.
    local casts

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---@param opts? table
    ---@return string uid
    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---Set up an activation for a unit (the spells_spec helper, verbatim).
    ---@param unit_id string
    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    ---Cast a spell the way a seat does: card in hand, through the real door.
    ---@param pk string
    ---@param card_name string
    ---@param also_in_hand? string[]
    local function cast(pk, card_name, also_in_hand)
        local hand = { card_name }
        for _, name in ipairs(also_in_hand or {}) do
            table.insert(hand, name)
        end
        State.players[pk].hand = hand
        Phases._action_spell(pk, card_name, nil)
    end

    ---Answer the decision currently on screen, the way a seat click would.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---Record every cast instead of resolving it (Spells is snapshot/restored).
    local function capture_casts()
        Spells.play_spell = function(pk, name, targets, _done)
            local copy = {}
            for i, v in ipairs(targets or {}) do
                copy[i] = v
            end
            table.insert(casts, { pk = pk, card_name = name, targets = copy })
            return { valid = true }
        end
    end

    ---Assert the EXACT set of option VALUES offered -- missing AND extras.
    ---@param expected any[]
    ---@param msg? string
    local function assert_options(expected, msg)
        local prefix = (msg or "option list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        local counts = {}
        local total = 0
        for _, opt in ipairs((State.pending_decision.context or {}).options or {}) do
            local v = type(opt) == "table" and opt.value or opt
            counts[v] = (counts[v] or 0) + 1
            total = total + 1
        end
        local want = {}
        for _, name in ipairs(expected) do
            want[name] = true
            assert.is_not_nil(counts[name], prefix .. "missing option: " .. tostring(name))
        end
        for got in pairs(counts) do
            assert.is_true(want[got] == true, prefix .. "unexpected option offered: " .. tostring(got))
        end
        assert.are.equal(#expected, total, prefix .. "wrong number of option entries")
    end

    ---The label painted for a given option value, or nil.
    ---@param value any
    ---@return string|nil
    local function option_label(value)
        for _, opt in ipairs((State.pending_decision and State.pending_decision.context or {}).options or {}) do
            if type(opt) == "table" and opt.value == value then
                return opt.label
            end
        end
        return nil
    end

    ---Assert the EXACT set of unit ids the painted unit picker offers.
    ---Read off context.valid_targets (the prompt's own recompute).
    ---@param expected string[]
    ---@param msg? string
    local function assert_candidates(expected, msg)
        local prefix = (msg or "candidate list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        assert.are.equal("action_select_spell_target", State.pending_decision.type, prefix .. "not a unit picker")
        local offered = {}
        local total = 0
        for _, entry in ipairs((State.pending_decision.context or {}).valid_targets or {}) do
            offered[entry.unit_id] = true
            total = total + 1
        end
        local want = {}
        for _, uid in ipairs(expected) do
            want[uid] = true
            assert.is_true(offered[uid] == true, prefix .. "missing candidate: " .. uid)
        end
        for got in pairs(offered) do
            assert.is_true(want[got] == true, prefix .. "unexpected candidate offered: " .. tostring(got))
        end
        assert.are.equal(#expected, total, prefix .. "wrong number of candidate entries")
    end

    ---@param list string[]
    ---@param name string
    ---@return boolean
    local function has(list, name)
        for _, c in ipairs(list) do
            if c == name then
                return true
            end
        end
        return false
    end

    ---A shallow copy of a pile, for byte-identical assertions.
    ---@param pile string[]
    ---@return string[]
    local function copy_pile(pile)
        local out = {}
        for i, v in ipairs(pile) do
            out[i] = v
        end
        return out
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        said = {}
        casts = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units here are logical-only; the button painters would silently drop
        -- every entry. Under test is the def data + resolver agreement.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---Seed and activate a player1 caster.
    ---@return string uid
    local function seed_caster()
        local caster = make_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
        activate_unit(caster)
        return caster
    end

    -- ============================================================
    -- G1. Hunter's Sense
    -- ============================================================

    describe("Hunter's Sense", function()
        it("paints exactly THREE cards when the window holds three distinct names", function()
            -- S35 verifier V1: the dedupe fixture below cannot pin the window
            -- SIZE -- its top-3 repeats "HS A", so the deduped top-3 and the
            -- deduped top-2 are the same two-element set, and peek_count = 2
            -- passed the whole suite. The printed card says "the top three";
            -- this is the assertion that holds the def's peek_count to it.
            seed_caster()
            State.players.player1.deck = { "HS P", "HS Q", "HS R", "HS S" }

            cast("player1", "Hunter's Sense")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "HS P", "HS Q", "HS R" }, "the window is the top THREE, not two and not four")
        end)

        it("raises the deduped top-3 picker and the answered keep reaches the hand", function()
            seed_caster()
            State.players.player1.deck = { "HS A", "HS B", "HS A", "HS D" }

            cast("player1", "Hunter's Sense")

            assert_pending("action_select_spell_slot_card_name", "the peek picker never opened")
            assert_options({ "HS A", "HS B" }, "deduped top-3 window (HS D sits below it)")

            answer({ card_name = "HS B" })

            assert.is_true(has(State.players.player1.hand, "HS B"), "the kept card must reach the hand")
            assert.is_false(has(State.players.player1.hand, "Hunter's Sense"), "the spell itself is discarded")
            -- The resolver SHUFFLES the whole deck after bottoming the rest
            -- (pre-existing behaviour), so only the multiset is an invariant
            -- -- never any position.
            assert.are.equal(3, #State.players.player1.deck, "4 - top3 + 2 shuffled back")
            assert.is_true(has(State.players.player1.deck, "HS D"), "the below-window card never left the deck")
            local hs_a = 0
            for _, c in ipairs(State.players.player1.deck) do
                if c == "HS A" then
                    hs_a = hs_a + 1
                end
            end
            assert.are.equal(2, hs_a, "both unkept copies went back")
            assert.are.equal(28, State.players.player1.echo, "2 echo spent")
        end)

        it("scripted bogus keep: refused loudly BEFORE any removal, deck byte-identical", function()
            seed_caster()
            State.players.player1.deck = { "HS A", "HS B", "HS C", "HS D" }
            table.insert(State.players.player1.hand, "Hunter's Sense")
            local before = copy_pile(State.players.player1.deck)

            Spells.play_spell("player1", "Hunter's Sense", { "Definitely Not There" })

            assert.is_true(
                said_anything_about("is not among the top"),
                "a bogus keep must be refused BY NAME, not silently mis-filed"
            )
            assert.are.same(before, State.players.player1.deck, "the deck must be untouched, order included")
            assert.is_false(has(State.players.player1.hand, "Definitely Not There"))
        end)

        it("a post-paint decline is COMPELLED: the keep re-raises instead of a free scry (ADJ-1)", function()
            -- The picker paints the hidden top-3 BEFORE anything is spent, so
            -- an abort-on-decline was a free, repeatable scry of the deck top.
            -- "Add one to your hand" is imperative: once you look, the choice
            -- is compelled (the Chaotic Bargain ruling-2 precedent).
            seed_caster()
            State.players.player1.deck = { "HS A", "HS B", "HS C", "HS D" }
            local before = copy_pile(State.players.player1.deck)

            cast("player1", "Hunter's Sense")

            assert_pending("action_select_spell_slot_card_name", "the peek picker never opened")
            assert.are.equal(true, State.pending_decision.context.mandatory, "the keep is FORCED once painted")

            answer("decline")

            assert_pending("action_select_spell_slot_card_name", "a decline must re-raise the compelled keep")
            assert.is_true(said_anything_about("cannot be declined"), "the re-prompt names the compulsion")
            assert.are.same(before, State.players.player1.deck, "the deck is untouched while the walk runs")
            -- S276 (owner ruling 2026-12-21, pay before looking): the 2 echo is spent before the look.
            assert.are.equal(28, State.players.player1.echo, "paid before the top 3 were shown")

            answer({ card_name = "HS B" })

            assert.is_true(has(State.players.player1.hand, "HS B"), "the walk still completes after the re-raise")
            assert.are.equal(28, State.players.player1.echo, "2 echo spent")
        end)
    end)

    -- ============================================================
    -- G1. Choice of Brutality
    -- ============================================================

    describe("Choice of Brutality", function()
        before_each(function()
            CARD_DB["CoB Keep Fixture"] = { card_type = "channel", echo_cost = 3 }
            CARD_DB["CoB Banish Fixture"] = { card_type = "unit", rank = "basic", echo_cost = 5, skills = {} }
        end)

        it("end-to-end: keep one of the top 2, banish the other, enemy takes its echo cost", function()
            seed_caster()
            local enemy = make_unit({ unit_id = "cob_e", owner = "player2", max_health = 10, position = { 5, 1, 5 } })
            State.players.player1.deck = { "CoB Keep Fixture", "CoB Banish Fixture", "CoB Below" }

            cast("player1", "Choice of Brutality")

            assert_pending("action_select_spell_slot_card_name", "the peek picker never opened")
            assert_options({ "CoB Keep Fixture", "CoB Banish Fixture" }, "the top-2 window")

            answer({ card_name = "CoB Keep Fixture" })

            assert_pending("action_select_spell_target", "the optional enemy slot must still prompt when enemies exist")
            answer({ target_id = enemy })

            assert.is_true(has(State.players.player1.hand, "CoB Keep Fixture"))
            assert.is_true(has(State.players.player1.banish, "CoB Banish Fixture"))
            assert.are.equal(5, State.units[enemy].health, "10 - banished echo cost 5")
            assert.are.equal(27, State.players.player1.echo, "3 echo spent")
        end)

        it("degrades with no enemies: the keep/banish still resolves, slot 2 skips (ruling)", function()
            seed_caster()
            State.players.player1.deck = { "CoB Keep Fixture", "CoB Banish Fixture" }

            cast("player1", "Choice of Brutality")

            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "CoB Banish Fixture" })

            assert.is_false(
                (State.pending_decision and State.pending_decision.type) == "action_select_spell_target",
                "an optional slot with zero candidates must skip, not prompt"
            )
            assert.is_true(has(State.players.player1.hand, "CoB Banish Fixture"), "the KEPT card (the unit this time)")
            assert.is_true(has(State.players.player1.banish, "CoB Keep Fixture"))
            assert.are.equal(27, State.players.player1.echo, "the cast still resolves at full price")
        end)

        it("scripted bogus keep: refused loudly, deck untouched, NOTHING banished", function()
            -- Today's resolver banishes BOTH peeked cards on a bogus keep.
            seed_caster()
            local enemy = make_unit({ unit_id = "cob_e2", owner = "player2", max_health = 10, position = { 5, 1, 5 } })
            State.players.player1.deck = { "CoB Keep Fixture", "CoB Banish Fixture", "CoB Below" }
            table.insert(State.players.player1.hand, "Choice of Brutality")
            local before = copy_pile(State.players.player1.deck)

            Spells.play_spell("player1", "Choice of Brutality", { "Definitely Not There", enemy })

            assert.is_true(said_anything_about("is not among the top"), "refused BY NAME")
            assert.are.same(before, State.players.player1.deck, "deck untouched, order included")
            assert.are.equal(0, #State.players.player1.banish, "nothing may be banished on a refused keep")
            assert.are.equal(10, State.units[enemy].health, "and nobody is damaged")
        end)

        it("a post-paint decline on the keep is COMPELLED: re-raises instead of a free scry (ADJ-1)", function()
            -- Same class as Hunter's Sense: the top-2 names are painted before
            -- anything is spent. The slot-2 half of the same leak is pinned by
            -- the two examples below.
            seed_caster()
            State.players.player1.deck = { "CoB Keep Fixture", "CoB Banish Fixture", "CoB Below" }
            local before = copy_pile(State.players.player1.deck)

            cast("player1", "Choice of Brutality")

            assert_pending("action_select_spell_slot_card_name", "the peek picker never opened")
            assert.are.equal(true, State.pending_decision.context.mandatory, "the keep is FORCED once painted")

            answer("decline")

            assert_pending("action_select_spell_slot_card_name", "a decline must re-raise the compelled keep")
            assert.is_true(said_anything_about("cannot be declined"), "the re-prompt names the compulsion")
            assert.are.same(before, State.players.player1.deck, "the deck is untouched while the walk runs")
            -- S276 (owner ruling 2026-12-21, pay before looking): the 3 echo is spent before the look.
            assert.are.equal(27, State.players.player1.echo, "paid before the top 2 were shown")

            answer({ card_name = "CoB Keep Fixture" })

            -- No enemies on the board: slot 2 skips and the cast completes.
            assert.is_true(has(State.players.player1.hand, "CoB Keep Fixture"), "the walk still completes")
            assert.is_true(has(State.players.player1.banish, "CoB Banish Fixture"))
            assert.are.equal(27, State.players.player1.echo, "3 echo spent")
        end)

        it("the ENEMY slot is COMPELLED once painted: a decline re-raises (ADJ-1's slot-2 half)", function()
            -- Compelling slot 1 alone did NOT close the free scry. The top-2
            -- names are painted at slot 1; a decline at slot 2 then aborted
            -- the whole walk with nothing spent -- the same peek-then-cancel,
            -- one prompt later. The ruling asked for decline_skips here, which
            -- the walk refuses on a unit slot BY NAME; `mandatory` is the
            -- channel it does have, and "Deal damage to an enemy" is
            -- imperative whenever an enemy exists.
            seed_caster()
            local enemy = make_unit({ unit_id = "cob_e4", owner = "player2", max_health = 10, position = { 5, 1, 5 } })
            State.players.player1.deck = { "CoB Keep Fixture", "CoB Banish Fixture", "CoB Below" }
            local before = copy_pile(State.players.player1.deck)

            cast("player1", "Choice of Brutality")
            assert_pending("action_select_spell_slot_card_name", "the peek picker never opened")
            answer({ card_name = "CoB Keep Fixture" })

            assert_pending("action_select_spell_target", "the enemy slot must raise while an enemy exists")
            assert.are.equal(
                true,
                State.pending_decision.context.mandatory,
                "no Cancel may be painted on the damage clause"
            )

            answer("cancel")

            assert_pending("action_select_spell_target", "a decline must re-raise, NOT abort the walk")
            assert.is_true(said_anything_about("cannot be declined"), "the re-prompt names the compulsion")
            assert.are.same(before, State.players.player1.deck, "the deck is untouched while the walk runs")
            assert.are.equal(0, #State.players.player1.banish, "and nothing is banished mid-walk")
            -- S276 (owner ruling 2026-12-21, pay before looking): spent before the look at slot 1.
            assert.are.equal(27, State.players.player1.echo, "paid before the top 2 were shown")

            answer({ target_id = enemy })

            assert.is_true(has(State.players.player1.hand, "CoB Keep Fixture"), "a real answer still advances")
            assert.is_true(has(State.players.player1.banish, "CoB Banish Fixture"))
            assert.are.equal(5, State.units[enemy].health, "10 - the banished card's echo cost 5")
            assert.are.equal(27, State.players.player1.echo, "3 echo spent")
        end)

        it("the compelled enemy slot never raises when the scan is empty -- the degrade survives (ADJ-1)", function()
            -- 🔴 THE HALF THAT STOPS `mandatory` FROM MAKING THE CARD
            -- UNCASTABLE. `optional` is read BEFORE the prompt (the walk's
            -- empty-candidate arm) and `mandatory` only after it is raised, so
            -- contract ruling 4's no-enemy degrade is untouched by the
            -- compulsion. Without this, a test that only pinned the re-raise
            -- would pass on a def that had lost `optional`.
            seed_caster()
            local own = make_unit({ unit_id = "cob_only_ally", owner = "player1", position = { 2, 1, 2 } })
            State.players.player1.deck = { "CoB Keep Fixture", "CoB Banish Fixture", "CoB Below" }

            cast("player1", "Choice of Brutality")
            answer({ card_name = "CoB Keep Fixture" })

            assert.is_false(
                (State.pending_decision and State.pending_decision.type) == "action_select_spell_target",
                "an empty enemy scan must skip the slot, not compel an unanswerable one"
            )
            assert.is_false(said_anything_about("cannot be declined"), "and nothing is re-prompted")
            assert.is_true(has(State.players.player1.hand, "CoB Keep Fixture"), "the keep clause stands")
            assert.is_true(has(State.players.player1.banish, "CoB Banish Fixture"), "the banish clause stands")
            assert.are.equal(
                State.units[own].max_health,
                State.units[own].health,
                "the caster's own unit takes nothing"
            )
            assert.are.equal(27, State.players.player1.echo, "the cast still resolves at full price")
        end)

        it("the RESOLVER refuses a scripted OWN-unit damage target -- keep/banish stand, no damage (ADJ-4)", function()
            -- Slot 2 is filter="enemies"; the damage tail never restated the
            -- side, so a scripted array could direct (and DEFEAT) the banished
            -- card's cost onto the caster's own unit.
            seed_caster()
            local own = make_unit({ unit_id = "cob_own", owner = "player1", max_health = 10, position = { 2, 1, 2 } })
            State.players.player1.deck = { "CoB Keep Fixture", "CoB Banish Fixture", "CoB Below" }
            table.insert(State.players.player1.hand, "Choice of Brutality")

            Spells.play_spell("player1", "Choice of Brutality", { "CoB Keep Fixture", own })

            assert.is_true(said_anything_about("is not an enemy"), "the damage side must be refused BY NAME")
            assert.is_true(has(State.players.player1.hand, "CoB Keep Fixture"), "the keep clause stands")
            assert.is_true(has(State.players.player1.banish, "CoB Banish Fixture"), "the banish clause stands")
            assert.are.equal(10, State.units[own].health, "the caster's own unit takes NOTHING")
        end)

        it("the RESOLVER tolerates a scripted '' enemy exactly like nil: full-charge degrade, no damage", function()
            -- The ADJ-1 ruling's slot-2 skip placeholder: keep/banish resolve,
            -- nobody is damaged, nothing is refused and nothing throws.
            seed_caster()
            local enemy = make_unit({ unit_id = "cob_e3", owner = "player2", max_health = 10, position = { 5, 1, 5 } })
            State.players.player1.deck = { "CoB Keep Fixture", "CoB Banish Fixture", "CoB Below" }
            table.insert(State.players.player1.hand, "Choice of Brutality")

            Spells.play_spell("player1", "Choice of Brutality", { "CoB Keep Fixture", "" })

            assert.is_true(has(State.players.player1.hand, "CoB Keep Fixture"))
            assert.is_true(has(State.players.player1.banish, "CoB Banish Fixture"))
            assert.are.equal(10, State.units[enemy].health, "'' means nobody to damage")
            assert.is_false(said_anything_about("is not an enemy"), "'' is a skip, never a refusal")
            assert.are.equal(27, State.players.player1.echo, "the cast resolves at full charge")
        end)
    end)

    -- ============================================================
    -- G2. Rewrite Destiny
    -- ============================================================

    describe("Rewrite Destiny", function()
        local ARRANGEMENTS = {
            { value = "both_top", deck = { "RD T1", "RD T2", "RD Rest" } },
            { value = "both_top_swap", deck = { "RD T2", "RD T1", "RD Rest" } },
            { value = "bottom_first", deck = { "RD T2", "RD Rest", "RD T1" } },
            { value = "bottom_second", deck = { "RD T1", "RD Rest", "RD T2" } },
            { value = "both_bottom", deck = { "RD Rest", "RD T1", "RD T2" } },
        }

        for _, case in ipairs(ARRANGEMENTS) do
            it("arrangement '" .. case.value .. "' produces the exact deck order", function()
                seed_caster()
                State.players.player1.deck = { "RD T1", "RD T2", "RD Rest" }

                cast("player1", "Rewrite Destiny")

                assert_pending("action_select_spell_slot_mode", "the arrangement picker never opened")
                assert_options(
                    { "both_top", "both_top_swap", "bottom_first", "bottom_second", "both_bottom" },
                    "the frozen 5-value vocabulary"
                )

                answer({ card_name = case.value })

                assert.are.same(case.deck, State.players.player1.deck, case.value)
                assert.are.equal(28, State.players.player1.echo, "2 echo spent")
            end)
        end

        it("a 1-card deck offers exactly the top/bottom vocabulary", function()
            seed_caster()
            State.players.player1.deck = { "RD Only" }

            cast("player1", "Rewrite Destiny")

            assert_pending("action_select_spell_slot_mode")
            assert_options({ "top", "bottom" }, "the 1-card vocabulary")

            answer({ card_name = "bottom" })

            assert.are.same({ "RD Only" }, State.players.player1.deck)
            assert.are.equal(28, State.players.player1.echo, "the cast resolves")
        end)

        it("a LEGACY pair-table scripted answer fails validation and touches NOTHING", function()
            -- Today's resolver accepts { {name, placement}, ... } and reorders
            -- the deck; the rewrite must leave it byte-identical.
            seed_caster()
            State.players.player1.deck = { "RD T1", "RD T2", "RD Rest" }
            table.insert(State.players.player1.hand, "Rewrite Destiny")
            local before = copy_pile(State.players.player1.deck)

            Spells.play_spell("player1", "Rewrite Destiny", { { "RD T1", "bottom" }, { "RD T2", "top" } })

            assert.is_true(said_anything_about("is not a legal arrangement"), "refused BY NAME")
            assert.are.same(before, State.players.player1.deck, "the deck must be BYTE-IDENTICAL")
        end)

        it("a bogus scalar scripted answer is refused and the deck is byte-identical", function()
            seed_caster()
            State.players.player1.deck = { "RD T1", "RD T2", "RD Rest" }
            table.insert(State.players.player1.hand, "Rewrite Destiny")
            local before = copy_pile(State.players.player1.deck)

            Spells.play_spell("player1", "Rewrite Destiny", { "sideways" })

            assert.is_true(said_anything_about("is not a legal arrangement"))
            assert.are.same(before, State.players.player1.deck)
        end)

        it("a post-paint decline on the arrangement is COMPELLED: re-raises instead of a free peek (ADJ-1)", function()
            -- The mode labels name BOTH peeked cards, so an abort-on-decline
            -- was a free look at the top 2. "Arrange them" is imperative.
            seed_caster()
            State.players.player1.deck = { "RD T1", "RD T2", "RD Rest" }
            local before = copy_pile(State.players.player1.deck)

            cast("player1", "Rewrite Destiny")

            assert_pending("action_select_spell_slot_mode", "the arrangement picker never opened")
            assert.are.equal(true, State.pending_decision.context.mandatory, "the arrangement is FORCED once painted")

            answer("decline")

            assert_pending("action_select_spell_slot_mode", "a decline must re-raise the compelled arrangement")
            assert.is_true(said_anything_about("cannot be declined"), "the re-prompt names the compulsion")
            assert.are.same(before, State.players.player1.deck, "the deck is untouched while the walk runs")
            -- S276 (owner ruling 2026-12-21, pay before looking): the 2 echo is spent before the look.
            assert.are.equal(28, State.players.player1.echo, "paid before the arrangement named the top 2")

            answer({ card_name = "both_top" })

            assert.are.same({ "RD T1", "RD T2", "RD Rest" }, State.players.player1.deck)
            assert.are.equal(28, State.players.player1.echo, "the walk still completes after the re-raise")
        end)

        it("an empty deck aborts pre-charge and the liveness mirror withholds the card", function()
            seed_caster()
            State.players.player1.deck = {}

            cast("player1", "Rewrite Destiny")

            assert.is_true(said_anything_about("No modes available"), "the mode branch owns the empty window")
            assert.are.equal(30, State.players.player1.echo, "nothing spent")
            assert.is_true(has(State.players.player1.hand, "Rewrite Destiny"), "the card stays in hand")

            local def = Spells.DEFINITIONS["Rewrite Destiny"]
            assert.is_false(
                Phases._slot_has_candidates("player1", def, def.target_slots[1], nil),
                "the mirror must agree: no deck, no offer"
            )
        end)
    end)

    -- ============================================================
    -- G3. Consume Carcass
    -- ============================================================

    describe("Consume Carcass", function()
        before_each(function()
            CARD_DB["CC Dead Fixture"] = { card_type = "unit", rank = "basic", echo_cost = 2, skills = {} }
        end)

        it("owner-first walk: mode(owner keys) -> card_name(chosen discard) -> ally, end to end", function()
            seed_caster()
            local ally = make_unit({
                unit_id = "cc_ally",
                owner = "player1",
                health = 5,
                max_health = 20,
                position = { 2, 1, 0 },
            })
            State.players.player1.discard = { "Twin Flames" }
            State.players.player2.discard = { "CC Dead Fixture", "Twin Flames", "CC Dead Fixture" }

            cast("player1", "Consume Carcass")

            assert_pending("action_select_spell_slot_mode", "the discard-owner picker never opened")
            assert_options({ "player2" }, "only discards holding a unit/seeker card are offered")
            assert.are.equal("Opponent's discard (2)", option_label("player2"), "pk-relative label with the unit count")

            answer({ card_name = "player2" })

            assert_pending("action_select_spell_slot_card_name", "the unit-name picker over the CHOSEN discard")
            assert_options({ "CC Dead Fixture" }, "deduped unit names of the chosen pile only")

            answer({ card_name = "CC Dead Fixture" })

            assert_pending("action_select_spell_target", "the ally slot")
            answer({ target_id = ally })

            assert.is_true(has(State.players.player2.discard, "CC Dead Fixture"), "the second copy remains")
            assert.are.equal(2, #State.players.player2.discard, "exactly ONE copy left the pile")
            assert.is_true(has(State.players.player2.banish, "CC Dead Fixture"))
            assert.are.equal(8, State.units[ally].health, "the ally recovered 3")
            assert.are.equal(28, State.players.player1.echo)
        end)

        it("the heal slot offers ALLIES only -- an enemy is never painted (S35 verifier V8)", function()
            -- The resolver-side side guard (ADJ-6) is pinned below, but the
            -- PICKER half was not: widening slot 3's filter to "any_unit" left
            -- the whole suite green while the panel offered every enemy on the
            -- board. The seat would pick one, the resolver would refuse it by
            -- name, and the cast has ALREADY banished the unit card and spent
            -- the echo -- the "picker must not offer what the resolver refuses"
            -- failure the S31 doctrine exists to prevent.
            local caster = seed_caster()
            local ally = make_unit({
                unit_id = "cc_ally_pick",
                owner = "player1",
                health = 5,
                max_health = 20,
                position = { 2, 1, 0 },
            })
            make_unit({
                unit_id = "cc_enemy_pick",
                owner = "player2",
                health = 5,
                max_health = 20,
                position = { 4, 1, 0 },
            })
            State.players.player2.discard = { "CC Dead Fixture" }

            cast("player1", "Consume Carcass")
            answer({ card_name = "player2" })
            answer({ card_name = "CC Dead Fixture" })

            -- The caster is itself an ally and is legitimately offered; the
            -- ENEMY is what must never appear.
            assert_candidates({ caster, ally }, "only the caster's own units may recover the 3 health")
        end)

        it("same name in BOTH discards: banished from the chosen pile only", function()
            seed_caster()
            local ally = make_unit({
                unit_id = "cc_ally2",
                owner = "player1",
                health = 5,
                max_health = 20,
                position = { 2, 1, 0 },
            })
            State.players.player1.discard = { "CC Dead Fixture" }
            State.players.player2.discard = { "CC Dead Fixture" }

            cast("player1", "Consume Carcass")

            assert_pending("action_select_spell_slot_mode")
            assert_options({ "player1", "player2" }, "both discards hold a unit")
            assert.are.equal("Your discard (1)", option_label("player1"), "the caster's own pile is 'Your discard'")

            answer({ card_name = "player1" })
            answer({ card_name = "CC Dead Fixture" })
            answer({ target_id = ally })

            -- The caster's discard now holds the SPELL (the cast tail), but
            -- not the banished unit card.
            assert.is_false(has(State.players.player1.discard, "CC Dead Fixture"), "the CHOSEN pile lost its copy")
            assert.is_true(has(State.players.player1.banish, "CC Dead Fixture"))
            assert.are.same({ "CC Dead Fixture" }, State.players.player2.discard, "the OTHER pile is untouched")
            assert.are.equal(0, #State.players.player2.banish)
        end)

        it("a quicken-context walk labels the piles for the WALK's pk, never State.active_player", function()
            -- Consume Carcass quickens during the opponent's activation, so the
            -- walk runs at a non-active pk (the A1 doctrine).
            State.active_player = "player1"
            State.players.player2.discard = { "CC Dead Fixture" }
            local def = Spells.DEFINITIONS["Consume Carcass"]

            Phases._walk_target_slots("player2", "Consume Carcass", def, {
                on_targets = function() end,
                on_cancel = function() end,
            })

            assert_pending("action_select_spell_slot_mode", "the walk must raise slot 1 for player2")
            assert.are.equal("player2", State.pending_decision.player_key, "asked at the caster's own seat")
            assert_options({ "player2" })
            assert.are.equal(
                "Your discard (1)",
                option_label("player2"),
                "player2's own pile must read 'Your discard' even while player1 is active"
            )
        end)

        it("a scripted bogus discard owner does nothing and throws nothing", function()
            seed_caster()
            local ally = make_unit({
                unit_id = "cc_ally3",
                owner = "player1",
                health = 5,
                max_health = 20,
                position = { 2, 1, 0 },
            })
            State.players.player1.discard = { "CC Dead Fixture" }
            table.insert(State.players.player1.hand, "Consume Carcass")

            Spells.play_spell("player1", "Consume Carcass", { "playerX", "CC Dead Fixture", ally })

            -- The spell itself still discards (the cast completed); the named
            -- unit card must not have moved anywhere.
            assert.is_true(has(State.players.player1.discard, "CC Dead Fixture"), "nothing banished")
            assert.are.equal(0, #State.players.player1.banish)
            assert.are.equal(5, State.units[ally].health, "no heal")
        end)

        it("the RESOLVER refuses a scripted ENEMY heal -- the banish stands (ADJ-6)", function()
            -- Slot 3 is filter="allies"; the heal clause never restated the
            -- side, so a scripted array donated the 3 healing to the opponent.
            seed_caster()
            local enemy = make_unit({
                unit_id = "cc_enemy",
                owner = "player2",
                health = 5,
                max_health = 20,
                position = { 5, 1, 5 },
            })
            State.players.player2.discard = { "CC Dead Fixture" }
            table.insert(State.players.player1.hand, "Consume Carcass")

            Spells.play_spell("player1", "Consume Carcass", { "player2", "CC Dead Fixture", enemy })

            assert.is_true(said_anything_about("is not your ally"), "the heal side must be refused BY NAME")
            assert.is_true(has(State.players.player2.banish, "CC Dead Fixture"), "the banish clause stands")
            assert.is_false(has(State.players.player2.discard, "CC Dead Fixture"))
            assert.are.equal(5, State.units[enemy].health, "no healing is donated to the opponent")
        end)
    end)

    -- ============================================================
    -- G4. Nature's Wrath
    -- ============================================================

    describe("Nature's Wrath", function()
        it("offers the terrain pieces by guid and the answered guid damages the occupants", function()
            seed_caster()
            State.terrain_pieces = {
                { guid = "nw_t1", position = { 5, 1, 5 }, radius = 5, skills = {} },
            }
            local on_it = make_unit({
                unit_id = "nw_on",
                owner = "player2",
                max_health = 10,
                position = { 5, 1, 5 },
            })
            local off_it = make_unit({
                unit_id = "nw_off",
                owner = "player2",
                max_health = 10,
                position = { 20, 1, 20 },
            })

            cast("player1", "Nature's Wrath")

            assert_pending("action_select_spell_slot_card_name", "the terrain picker never opened")
            assert_options({ "nw_t1" }, "value = the terrain GUID (what the resolver reads)")
            assert.are.equal("Terrain #1", option_label("nw_t1"), "a nameless entry falls back to 'Terrain #index'")

            answer({ card_name = "nw_t1" })

            assert.are.equal(8, State.units[on_it].health, "occupant takes 2")
            assert.are.equal(10, State.units[off_it].health, "off-terrain unit untouched")
            assert.are.equal(28, State.players.player1.echo)
        end)

        it("no terrain on the table: the liveness mirror withholds the card", function()
            State.terrain_pieces = {}
            local def = Spells.DEFINITIONS["Nature's Wrath"]
            assert.is_false(Phases._slot_has_candidates("player1", def, def.target_slots[1], nil))

            State.terrain_pieces = { { guid = "nw_t2", position = { 0, 1, 0 }, radius = 3, skills = {} } }
            assert.is_true(Phases._slot_has_candidates("player1", def, def.target_slots[1], nil))
        end)
    end)

    -- ============================================================
    -- G6. Answer the Call
    -- ============================================================

    describe("Answer the Call", function()
        ---An engaged player1 ally at {10,1,0} (enemy at {10.5,1,0}).
        ---@return string ally uid
        ---@return string enemy uid
        local function seed_engaged_ally()
            local ally = make_unit({ unit_id = "atc_ally", owner = "player1", position = { 10, 1, 0 } })
            local enemy = make_unit({ unit_id = "atc_enemy", owner = "player2", position = { 10.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(ally), "precondition: the ally must be engaged")
            return ally, enemy
        end

        it("offers only affordable unit/seeker hand cards -- never the spell itself, never a channel", function()
            seed_caster()
            seed_engaged_ally()

            cast("player1", "Answer the Call", { "Armored Revenant", "Twin Flames" })

            assert_pending("action_select_spell_slot_card_name", "the hand picker never opened")
            -- echo 30, spell cost 2 -> 28 covers Armored Revenant (5).
            -- Twin Flames is a channel; "Answer the Call" is the cast card
            -- itself, still in the logical hand during the walk (B-R3 class).
            assert_options({ "Armored Revenant" }, "unit/seeker + affordable only")
        end)

        it("withholds a unit the caster cannot afford AFTER the spell's own cost", function()
            seed_caster()
            seed_engaged_ally()
            State.players.player1.echo = 6 -- 6 - 2 = 4 < 5

            cast("player1", "Answer the Call", { "Armored Revenant" })

            assert.is_true(
                said_anything_about("No cards to name"),
                "an unaffordable-only hand must abort pre-charge, not offer a unit the resolver then refuses"
            )
            assert.are.equal(6, State.players.player1.echo, "nothing spent")
        end)

        it("gates the ally slot on engagement and deploys within range, end to end", function()
            local caster = seed_caster()
            local ally = seed_engaged_ally()

            cast("player1", "Answer the Call", { "Armored Revenant" })

            answer({ card_name = "Armored Revenant" })

            assert_pending("action_select_spell_target", "the engaged-ally slot")
            assert_candidates({ ally }, "the unengaged caster must not be offered")
            assert.is_false(Engagement.is_engaged(caster), "precondition: the caster is not engaged")

            answer({ target_id = ally })

            assert_pending("action_select_spell_slot_position", "the anchored position slot")
            -- S58 (CA-21): rim-to-rim -- 2.2" centre = rim 0.7 with two 0.75"
            -- bases, on the side away from the enemy. (10.9 used to stack it.)
            answer({ destination = { 7.8, 1, 0 } })

            local deployed = nil
            for uid, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    deployed = uid
                end
            end
            assert.is_not_nil(deployed, "the reinforcement must be deployed")
            assert.are.equal(23, State.players.player1.echo, "30 - 2 (spell) - 5 (unit echo)")
        end)

        it("refuses an out-of-range drop at the picker (+0.001 boundary) and accepts the in-range retry", function()
            seed_caster()
            local ally = seed_engaged_ally()

            cast("player1", "Answer the Call", { "Armored Revenant" })
            answer({ card_name = "Armored Revenant" })
            answer({ target_id = ally })

            assert_pending("action_select_spell_slot_position")
            -- S58 (CA-21): the boundary is rim-to-rim -- centre minus 1.5".
            answer({ destination = { 7.498, 1, 0 } }) -- rim 1.002 > 1.001

            -- S179 fix round (P-B): a human seat's prompt arms the drag, whose range
            -- refusal says what the HUD sentence says (the rule is unchanged)
            assert.is_true(
                said_anything_about("base must reach inside the green ring"),
                "the refusal must name the rule"
            )
            assert_pending("action_select_spell_slot_position", "a refused destination re-raises the same slot")

            answer({ destination = { 7.4995, 1, 0 } }) -- rim 1.0005 <= 1.001

            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    deployed = u
                end
            end
            assert.is_not_nil(deployed, "the boundary-inclusive drop must deploy")
        end)

        it("aborts pre-charge when no ally is engaged", function()
            seed_caster()
            make_unit({ unit_id = "atc_lone", owner = "player1", position = { 10, 1, 0 } })
            Engagement.update()

            cast("player1", "Answer the Call", { "Armored Revenant" })
            answer({ card_name = "Armored Revenant" })

            assert.is_true(said_anything_about("No valid targets"), "no engaged ally, no cast")
            assert.are.equal(30, State.players.player1.echo, "nothing spent")
            assert.is_true(has(State.players.player1.hand, "Answer the Call"), "the card stays in hand")
        end)

        it("the RESOLVER refuses a scripted out-of-range position before the unit echo is deducted", function()
            -- The picker can be bypassed by any driver (or Stage 3's bot); the
            -- range rule must hold at the resolver too.
            seed_caster()
            local ally = seed_engaged_ally()
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", ally, { 15, 1, 0 } })

            assert.is_true(said_anything_about("not within reinforcement range"), "refused BY NAME")
            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    deployed = u
                end
            end
            assert.is_nil(deployed, "nothing deploys at 5 inches")
            assert.are.equal(28, State.players.player1.echo, "the spell's 2 echo is spent; the unit's 5 is NOT")
            assert.is_true(has(State.players.player1.hand, "Armored Revenant"), "the unit card stays in hand")
        end)

        it("the RESOLVER accepts the same +0.001 boundary the picker does", function()
            seed_caster()
            local ally = seed_engaged_ally()
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            -- S58 (CA-21): rim 1.0005 (centre 2.5005 minus two 0.75" bases).
            Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", ally, { 7.4995, 1, 0 } })

            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    deployed = u
                end
            end
            assert.is_not_nil(deployed, "rim 1.0005 <= 1.001: the two layers must agree on the boundary")
        end)

        it("the RESOLVER refuses a scripted ENEMY anchor -- the ally SIDE mirror (ADJ-2)", function()
            -- The resolver mirrored the def's engagement predicate and range
            -- but never the ally SIDE: a scripted array naming an engaged
            -- ENEMY deployed the reinforcement within 1 inch of that enemy --
            -- the teleport class the range mirror exists to close.
            seed_caster()
            local _, enemy = seed_engaged_ally()
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            -- 0.7 inches from the ENEMY, 1.2 from the caster's own ally.
            Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", enemy, { 11.2, 1, 0 } })

            assert.is_true(said_anything_about("is not your ally"), "refused BY NAME")
            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    deployed = u
                end
            end
            assert.is_nil(deployed, "nothing deploys to an enemy anchor")
            assert.are.equal(28, State.players.player1.echo, "the spell's 2 echo is spent; the unit's 5 is NOT")
            assert.is_true(has(State.players.player1.hand, "Armored Revenant"), "the unit card stays in hand")
        end)

        it("the RESOLVER refuses a malformed position table LOUDLY instead of throwing post-charge (ADJ-5)", function()
            -- type(position)=="table" alone let {"a",1,2} (or the natural
            -- {destination=...} envelope typo) reach Movement.distance and
            -- throw arithmetic AFTER the 2 echo was charged, inside a drain's
            -- pcall -- the documented silent-failure class.
            seed_caster()
            local ally = seed_engaged_ally()
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", ally, { "a", 1, 2 } })

            assert.is_true(said_anything_about("is not a battlefield point"), "refused BY NAME, no throw")
            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    deployed = u
                end
            end
            assert.is_nil(deployed, "nothing deploys at a garbage point")
            assert.are.equal(28, State.players.player1.echo, "the spell's 2 echo is spent pre-resolver (S31)")
            assert.is_true(has(State.players.player1.hand, "Armored Revenant"), "the unit card stays in hand")
        end)

        it("the RESOLVER refuses the {destination=...} ENVELOPE typo the same way (ADJ-5)", function()
            -- 🔴 ITS OWN EXAMPLE, DELIBERATELY. This used to be a second cast
            -- appended to the example above, and it proved NOTHING: the engine
            -- allows one channel per activation, so
            -- State.current_activation.channel_played (set by the first cast)
            -- refused the second PRE-CHARGE and it never reached the resolver
            -- at all. The echo assertion read 28 instead of 26 and the
            -- envelope shape was never exercised. A fresh example gets a fresh
            -- activation -- and a fresh `said`, so the by-name assertion below
            -- can only be satisfied by THIS cast's refusal.
            seed_caster()
            local ally = seed_engaged_ally()
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            Spells.play_spell(
                "player1",
                "Answer the Call",
                { "Armored Revenant", ally, { destination = { 10.9, 1, 0 } } }
            )

            assert.is_true(said_anything_about("is not a battlefield point"), "refused BY NAME, no throw")
            assert.is_false(
                said_anything_about("already played a channel"),
                "the RESOLVER must be what refused -- not the channel-per-activation gate"
            )
            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    deployed = u
                end
            end
            assert.is_nil(deployed, "an envelope where a point belongs deploys nothing")
            assert.are.equal(
                28,
                State.players.player1.echo,
                "the spell's 2 echo is spent pre-resolver; the unit's 5 is NOT"
            )
            assert.is_true(has(State.players.player1.hand, "Armored Revenant"), "the unit card stays in hand")
        end)

        it("the RESOLVER refuses an unaffordable scripted unit LOUDLY, not in silence (ADJ-7)", function()
            -- One clause below the loud range refusal, the affordability
            -- refusal spent the spell's 2 echo, deployed nothing and printed
            -- nothing (contract ruling 5 made affordability first-class here).
            seed_caster()
            local ally = seed_engaged_ally()
            State.players.player1.echo = 6 -- 6 - 2 (spell) = 4 < 5 (Armored Revenant)
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            -- A LEGAL point (S58: 2.2" centre, rim 0.7), so the refusal under
            -- test is the affordability one and not the destination's.
            -- S74 (amended): the seam's reserve (Spells.pay_cast_cost, the def's
            -- echo_reserve) now refuses this cast BEFORE the spell is paid --
            -- no payment can cover spell + unit, so the shortfall is named by
            -- the cast's own refusal and nothing is spent. Was: the spell's 2
            -- spent, then the resolver refused loudly.
            local r = Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", ally, { 7.8, 1, 0 } })

            assert.is_false(r and r.valid, "the cast is refused")
            assert.are.equal("insufficient echo", r and r.reason, "the shortfall must be named")
            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    deployed = u
                end
            end
            assert.is_nil(deployed, "nothing deploys unaffordable")
            assert.are.equal(6, State.players.player1.echo, "nothing is spent: refused before payment")
            assert.is_true(has(State.players.player1.hand, "Answer the Call"), "the spell stays in hand")
            assert.is_true(has(State.players.player1.hand, "Armored Revenant"), "the unit card stays in hand")
        end)
    end)

    -- ============================================================
    -- G6. Chaotic Bargain
    -- ============================================================

    describe("Chaotic Bargain", function()
        it("even roll: the discard question is never asked and the resolver draws 2", function()
            seed_caster()
            Combat._die_override = 4
            State.players.player1.deck = { "CB D1", "CB D2", "CB D3" }

            cast("player1", "Chaotic Bargain", { "Twin Flames" })

            assert.is_true(
                State.pending_decision == nil or State.pending_decision.type ~= "action_select_spell_slot_card_name",
                "even -> the discard slot must fn-skip, no picker"
            )
            assert.is_true(has(State.players.player1.hand, "CB D1"), "drew 1 of 2")
            assert.is_true(has(State.players.player1.hand, "CB D2"), "drew 2 of 2")
            assert.is_true(has(State.players.player1.hand, "Twin Flames"), "nothing was discarded")
            assert.are.same({ "CB D3" }, State.players.player1.deck)
            assert.are.equal(28, State.players.player1.echo)
        end)

        it("odd roll: the discard is COMPELLED, and the spell itself is not an option (B-R3)", function()
            seed_caster()
            Combat._die_override = 3
            State.players.player1.deck = { "CB D1", "CB D2" }

            cast("player1", "Chaotic Bargain", { "Twin Flames" })

            assert_pending("action_select_spell_slot_card_name", "odd -> the discard picker must raise")
            assert.are.equal(true, State.pending_decision.context.mandatory, "the printed discard is FORCED")
            -- The logical hand still holds "Chaotic Bargain" during the walk;
            -- offering it lets the cast discard ITSELF (the B-R3 class).
            assert_options({ "Twin Flames" }, "the cast spell must be excluded from its own discard pick")

            answer({ card_name = "Twin Flames" })

            assert.is_true(has(State.players.player1.discard, "Twin Flames"), "the pick is discarded")
            assert.is_true(has(State.players.player1.hand, "CB D1"), "and 1 card is drawn")
            assert.is_false(has(State.players.player1.hand, "CB D2"))
        end)

        it("odd roll with nothing else in hand: the optional empty window skips and 1 is drawn", function()
            seed_caster()
            Combat._die_override = 5
            State.players.player1.deck = { "CB D1", "CB D2" }

            cast("player1", "Chaotic Bargain")

            assert.is_true(has(State.players.player1.hand, "CB D1"), "drew 1 with no discard")
            assert.is_false(has(State.players.player1.hand, "CB D2"), "exactly 1")
            assert.are.equal(28, State.players.player1.echo)
        end)

        it("a scripted non-number roll is refused loudly and draws nothing", function()
            seed_caster()
            State.players.player1.deck = { "CB D1", "CB D2" }
            table.insert(State.players.player1.hand, "Chaotic Bargain")

            Spells.play_spell("player1", "Chaotic Bargain", { "banana" })

            assert.is_true(said_anything_about("is not a die value"), "refused BY NAME")
            assert.are.equal(2, #State.players.player1.deck, "no draws on a refused roll")
        end)

        it("a scripted '' dodge of the compelled odd discard is refused LOUDLY (ADJ-3)", function()
            -- The walk's fn-mandatory closes the picker only; the scripted
            -- door kept the full hand and still drew. The skip is legitimate
            -- ONLY when the hand holds no card passing the def's own slot-2
            -- filter (name ~= "Chaotic Bargain").
            seed_caster()
            State.players.player1.deck = { "CB D1", "CB D2" }
            State.players.player1.hand = { "Chaotic Bargain", "Twin Flames", "Armored Revenant" }

            Spells.play_spell("player1", "Chaotic Bargain", { 3, "" })

            assert.is_true(said_anything_about("compels a discard"), "refused BY NAME")
            assert.is_true(has(State.players.player1.hand, "Twin Flames"), "nothing discarded")
            assert.is_true(has(State.players.player1.hand, "Armored Revenant"))
            assert.are.equal(2, #State.players.player1.deck, "and nothing drawn on the refused dodge")
        end)

        it("a scripted not-in-hand discard name is the same refused dodge (ADJ-3)", function()
            -- Phases._discard_from_hand returns nil silently on a missing
            -- name; unchecked, that was the second door through the same wall.
            seed_caster()
            State.players.player1.deck = { "CB D1", "CB D2" }
            State.players.player1.hand = { "Chaotic Bargain", "Twin Flames" }

            Spells.play_spell("player1", "Chaotic Bargain", { 3, "NotInHand" })

            assert.is_true(said_anything_about("compels a discard"), "refused BY NAME")
            assert.is_true(has(State.players.player1.hand, "Twin Flames"), "nothing discarded")
            assert.are.equal(2, #State.players.player1.deck, "nothing drawn")
        end)

        it("the legitimate no-discard skip still resolves: only the cast copy held, odd draws 1 (ADJ-3)", function()
            -- The cast copy is STILL in the logical hand at resolver time
            -- (hand->discard runs in post_resolved), so 'hand non-empty' would
            -- wrongly refuse this degrade -- the filter-passing check is the
            -- corrected shape.
            seed_caster()
            State.players.player1.deck = { "CB D1", "CB D2" }
            State.players.player1.hand = { "Chaotic Bargain" }

            Spells.play_spell("player1", "Chaotic Bargain", { 3, "" })

            assert.is_false(said_anything_about("compels a discard"), "an empty window is a legitimate skip")
            assert.is_true(has(State.players.player1.hand, "CB D1"), "1 drawn")
            assert.are.same({ "CB D2" }, State.players.player1.deck)
        end)
    end)

    -- ============================================================
    -- G6. Deadly Bargain
    -- ============================================================

    describe("Deadly Bargain", function()
        before_each(function()
            CARD_DB["DB Plain Unit"] = { card_type = "unit", rank = "basic", echo_cost = 2, skills = {} }
        end)

        ---A basic-rank ally the candidate_filter accepts.
        ---@return string uid
        local function seed_bargain_ally()
            return make_unit({
                unit_id = "db_ally",
                owner = "player1",
                card_name = "Armored Revenant",
                position = { 3, 1, 3 },
            })
        end

        it("gates slot 1 on basic/elite rank (the caster's row-less unit is not offered)", function()
            seed_caster()
            local ally = seed_bargain_ally()

            cast("player1", "Deadly Bargain", { "Tragedy of Greed" })

            assert_pending("action_select_spell_target", "the banish slot")
            assert_candidates({ ally }, "only the basic/elite ally; 'Test Unit' has no CARD_DB row")
        end)

        it("aborts pre-charge when no basic/elite ally exists", function()
            seed_caster()

            cast("player1", "Deadly Bargain", { "Tragedy of Greed" })

            assert.is_true(said_anything_about("No valid targets"))
            assert.are.equal(30, State.players.player1.echo, "nothing spent")
        end)

        it("composes {ally, '', ''} when both optional slots are declined", function()
            capture_casts()
            seed_caster()
            local ally = seed_bargain_ally()
            State.players.player1.discard = { "DB Plain Unit" }

            cast("player1", "Deadly Bargain", { "Tragedy of Greed" })

            answer({ target_id = ally })
            assert_pending("action_select_spell_slot_card_name", "the discard-return slot")
            answer("decline")
            assert_pending("action_select_spell_slot_card_name", "the Spirit slot")
            answer("decline")

            assert.are.equal(1, #casts)
            assert.are.same({ ally, "", "" }, casts[1].targets, "declined slots contribute their '' placeholders")
        end)

        it("composes {ally, ret, ''} when only the discard return is taken", function()
            capture_casts()
            seed_caster()
            local ally = seed_bargain_ally()
            State.players.player1.discard = { "DB Plain Unit", "Twin Flames" }

            cast("player1", "Deadly Bargain", { "Tragedy of Greed" })

            answer({ target_id = ally })
            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "DB Plain Unit" }, "unit/seeker cards of the caster's discard only")
            answer({ card_name = "DB Plain Unit" })
            answer("decline")

            assert.are.equal(1, #casts)
            assert.are.same({ ally, "DB Plain Unit", "" }, casts[1].targets)
        end)

        it("offers only Spirit unit cards on slot 3 and composes {ally, '', spirit}", function()
            capture_casts()
            seed_caster()
            local ally = seed_bargain_ally()
            State.players.player1.discard = {}

            cast("player1", "Deadly Bargain", { "Tragedy of Greed", "DB Plain Unit" })

            answer({ target_id = ally })
            -- The empty discard SKIPS slot 2 with its placeholder (no prompt).
            assert_pending("action_select_spell_slot_card_name", "the Spirit slot")
            -- "Deadly Bargain" (channel) and "DB Plain Unit" (no Spirit
            -- subtype) are both excluded -- the filter mirrors the resolver.
            assert_options({ "Tragedy of Greed" }, "Spirit unit/seeker cards only")
            answer({ card_name = "Tragedy of Greed" })

            assert.are.equal(1, #casts)
            assert.are.same({ ally, "", "Tragedy of Greed" }, casts[1].targets)
        end)

        it("end to end: banish, skip the return, deploy the Spirit in the ally's place", function()
            seed_caster()
            local ally = seed_bargain_ally()
            State.players.player1.discard = {}

            cast("player1", "Deadly Bargain", { "Tragedy of Greed" })

            answer({ target_id = ally })
            answer({ card_name = "Tragedy of Greed" })

            assert.is_nil(State.units[ally], "the ally is banished")
            assert.is_true(has(State.players.player1.banish, "Armored Revenant"))
            local spirit = nil
            for uid, u in pairs(State.units) do
                if u.card_name == "Tragedy of Greed" then
                    spirit = uid
                end
            end
            assert.is_not_nil(spirit, "the Spirit is deployed")
            assert.are.equal(3, State.units[spirit].position[1], "in the banished ally's place")
        end)

        it("the RESOLVER refuses a scripted non-Spirit slot-3 name -- the deploy clause only", function()
            -- Today the resolver deploys ANY named hand card (the
            -- Decree-of-Valcaris class hole).
            seed_caster()
            local ally = seed_bargain_ally()
            State.players.player1.hand = { "Deadly Bargain", "DB Plain Unit" }
            State.players.player1.echo = 30

            Spells.play_spell("player1", "Deadly Bargain", { ally, "", "DB Plain Unit" })

            assert.is_true(said_anything_about("is not a Spirit"), "refused BY NAME")
            assert.is_nil(State.units[ally], "the banish clause still resolves")
            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "DB Plain Unit" then
                    deployed = u
                end
            end
            assert.is_nil(deployed, "the non-Spirit must NOT deploy")
            assert.is_true(has(State.players.player1.hand, "DB Plain Unit"), "the card stays in hand")
        end)
    end)
end)
