require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("phases")
require("endgame")
-- Soul Tethering's "the card list renders nothing" exit is a UI-layer
-- condition (UI_Decision._show_card_pick_panel returns false when it painted
-- nothing, G4), and the claim under test is about ui.lua's own behaviour --
-- so it is driven through the REAL UI_Decision.show rather than a spec's model
-- of it. Loading ui.lua has no other effect here: nothing in this file installs
-- State._on_pending_decision globally, and ui.lua pulls in no further modules.
require("ui")

-- =========================================================
-- Test helpers
-- =========================================================

local function make_unit(id, owner, card_name, opts)
    opts = opts or {}
    local card = CARD_DB and CARD_DB[card_name]
    local stats = opts.stats or (card and card.stats) or { hp = 10, acc = 5, def = 10, spd = 5, pow = "5/2", rng = 6 }
    State.units[id] = {
        card_name = card_name or "TestUnit",
        owner = owner,
        position = opts.position or { x = 0, y = 0, z = 0 },
        health = opts.health or (stats.hp or 10),
        max_health = opts.max_health or (stats.hp or 10),
        stats = stats,
        skills = opts.skills or {},
        attachments = opts.attachments or {},
        guid = opts.guid or id,
        exhausted = opts.exhausted or false,
    }
    return State.units[id]
end

local function setup_activation(unit_id)
    State.current_activation = {
        unit_id = unit_id,
        ap = Config.AP_PER_ACTIVATION,
        channel_played = false,
        ranged_attacks = 0,
        spell_played = false,
        melee_hits = {},
        dash_available = false,
        dash_used = false,
        single_minded = false,
        sm_choice = nil,
        sm_free_used = false,
        free_melee_attack = false,
        free_move = false,
        hits_scored_against = {},
        granted_actions = {},
        defeated_allies = {},
        hazardous_applied = {},
        skill_usage = {},
        spell_focus_active = false,
        channels_played_from_hand = 0,
        protection_uses = {},
        fang_used = false,
        spelleater_used = false,
        is_charging = false,
        unit_discarded_this_activation = false,
    }
end

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("Legacies", function()
    ---🔴 S31. Several tests below need "a cheap channel that raises no target
    ---picker", so that what they measure is the LEGACY under test -- the
    ---channel_played gate, the echo discount arithmetic, the once-per-activation
    ---privilege -- and not a targeting flow. They used to get that property by
    ---BORROWING it from `Barter`, which happened to declare no target shape.
    ---
    ---S31 migrated Barter onto the multi-slot protocol and the property vanished
    ---underneath four of them. That is not a bug in either place: the tests were
    ---hostage to an unrelated card's targeting, and every cheap channel in the
    ---game is eventually migrated, so substituting a different card only moves
    ---the trip-wire. Strip the shape explicitly instead, and the tests stop
    ---caring what any wave does next.
    ---@type table<string, table>
    local stripped_defs = {}

    ---Make a def behave as a no-target-shape spell for the duration of one test.
    ---@param card_name string
    local function without_target_shape(card_name)
        local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
        if not def or stripped_defs[card_name] then
            return
        end
        stripped_defs[card_name] = { target_slots = def.target_slots, target_filter = def.target_filter }
        def.target_slots = nil
        def.target_filter = nil
    end

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Combat.reset()
        if ResolutionStack and ResolutionStack.reset then
            ResolutionStack.reset()
        end
        State._decision_auto_resolver = nil
        -- Barter is this file's stand-in for a cheap shapeless CHANNEL and
        -- Death Undone for a cheap shapeless SWIFT. Stripped here rather than
        -- per-test so a further test cannot be written that quietly depends on
        -- the migrated shape instead. S31 migrated both, which is how the pair
        -- was found: Barter took four tests down and Death Undone one more,
        -- and the second only surfaced once the first was fixed.
        without_target_shape("Barter")
        without_target_shape("Death Undone")
    end)

    after_each(function()
        for card_name, saved in pairs(stripped_defs) do
            local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
            if def then
                def.target_slots = saved.target_slots
                def.target_filter = saved.target_filter
            end
        end
        stripped_defs = {}
    end)

    -- =========================================================
    -- Infrastructure
    -- =========================================================

    describe("dispatch", function()
        it("dispatches known legacy skills via Legacies.register", function()
            local ok = Legacies.register("player1", "Cursed Resolve")
            assert.is_true(ok)
        end)

        it("returns false for unknown skills", function()
            local ok = Legacies.register("player1", "Nonexistent Skill")
            assert.is_false(ok)
        end)

        it("EffectRegistry._dispatch_legacy_skill delegates to Legacies", function()
            EffectRegistry._dispatch_legacy_skill("player1", "Cursed Resolve")
            -- Should have registered the handler (verify by checking Events has it)
            assert.is_truthy(Events._handlers_by_source["legacy:cursed_resolve:player1"])
        end)
    end)

    -- =========================================================
    -- 1. Cursed Resolve
    -- =========================================================

    describe("Cursed Resolve", function()
        before_each(function()
            Legacies.register("player1", "Cursed Resolve")
        end)

        it("gains 2 echo when owner discards a card", function()
            State.players.player1.echo = 5
            State.players.player1.hand = { "TestCard" }
            Phases._discard_from_hand("player1", "TestCard")
            assert.are.equal(7, State.players.player1.echo)
        end)

        it("does not trigger for opponent discards", function()
            State.players.player1.echo = 5
            State.players.player2.hand = { "TestCard" }
            Phases._discard_from_hand("player2", "TestCard")
            assert.are.equal(5, State.players.player1.echo)
        end)

        -- S160 (round 13, review10c W1; delegated ruling 25): this example used
        -- to assert the opposite ("triggers on spell discard too", +2 for a
        -- played spell) with no rule cited. Rulebook p27: "Discard a card:
        -- Whenever an effect orders a player to discard a card ..."; a played
        -- spell going to the pile (game_rules.md 7.3 step 8) is not a discard.
        it("does not trigger when a played or cancelled spell reaches the discard (W1)", function()
            State.players.player1.echo = 3
            for _, src in ipairs({ "spell_played", "reactive_swift" }) do
                Events.fire("on_card_discarded", {
                    player_key = "player1",
                    card_name = "SomeSpell",
                    source = src,
                })
            end
            assert.are.equal(3, State.players.player1.echo)
        end)

        it("still triggers on an effect's discard of a card from the deck (Chaotic Impulse)", function()
            State.players.player1.echo = 3
            Events.fire("on_card_discarded", {
                player_key = "player1",
                card_name = "SomeUnit",
                source = "chaotic_impulse",
            })
            assert.are.equal(5, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- 2. Essence Burst
    -- =========================================================

    describe("Essence Burst", function()
        -- S72 (RP-11 / D-9): these three used to FABRICATE `spell_cost` on a
        -- hand-fired on_health_recovered -- a field no emitter ever wrote, which
        -- is how a handler that never dealt damage in a real game passed. They
        -- now drive a real Healing Light through Spells.play_spell. The full
        -- matrix lives in spec/s72_essence_burst_spec.lua.
        before_each(function()
            Legacies.register("player1", "Essence Burst")
            make_unit("ally1", "player1", "TestUnit", { position = { x = 0, y = 0, z = 0 }, health = 4 })
            make_unit("enemy1", "player2", "TestUnit", { position = { x = 1, y = 0, z = 0 }, health = 20 })
            setup_activation("ally1")
            State.players.player1.echo = 10
            table.insert(State.players.player1.hand, "Healing Light")
        end)

        it("deals the spell's printed cost to the engaged enemy when a spell heals the ally", function()
            Engagement._engaged_pairs = {
                ["ally1|enemy1"] = { "ally1", "enemy1" },
            }
            local done = 0
            Spells.play_spell("player1", "Healing Light", { "ally1" }, function()
                done = done + 1
            end)
            assert.are.equal(1, done)
            assert.are.equal(9, State.units.ally1.health)
            assert.are.equal(18, State.units.enemy1.health) -- Healing Light costs 2
        end)

        it("does not trigger for non-spell heals", function()
            Engagement._engaged_pairs = {
                ["ally1|enemy1"] = { "ally1", "enemy1" },
            }
            Combat.recover_health("ally1", 5, { source = "skill" })
            assert.are.equal(9, State.units.ally1.health)
            assert.are.equal(20, State.units.enemy1.health)
        end)

        it("does not trigger if no enemy engaged with healed ally", function()
            Engagement._engaged_pairs = {}
            Spells.play_spell("player1", "Healing Light", { "ally1" }, function() end)
            assert.are.equal(9, State.units.ally1.health)
            assert.are.equal(20, State.units.enemy1.health)
        end)
    end)

    -- =========================================================
    -- 3. Relentless Surge (C4, Phase C reactive-prompt rewrite)
    --
    -- "Whenever you activate an ally you own, you may discard a card. If
    -- you do, that ally moves up to 3 inches." The mover is the ACTIVATING
    -- unit itself (data.unit_id) -- the old `choice.ally_id` free pick was
    -- never what the card says. This fires from a BARE on_activation_start
    -- Events.fire (no done(), no continuations drain, unlike Death's
    -- Whisper / Call the Fallen / Liastrum Transmuter above), so every path
    -- out of the callback / on_refused must chain back to either
    -- Phases._prompt_action() or Phases._handoff_if_activation_ended(owner)
    -- -- see phases.lua:343-366's doc block for the obligation this rewrite
    -- closes.
    -- =========================================================

    describe("Relentless Surge", function()
        local saved_bridge, saved_prompt_action, saved_handoff, saved_prompt_granted_move
        before_each(function()
            Legacies.register("player1", "Relentless Surge")
            -- Same defensive nil-out as Call the Fallen / Liastrum above:
            -- this file never requires "bridge", but busted runs every spec
            -- file in one process, so a prior file can leave _G.Bridge
            -- pointing at the real module.
            saved_bridge = _G.Bridge
            _G.Bridge = nil
            saved_prompt_action = Phases._prompt_action
            saved_handoff = Phases._handoff_if_activation_ended
            saved_prompt_granted_move = Phases._prompt_granted_move
        end)

        after_each(function()
            _G.Bridge = saved_bridge
            Phases._prompt_action = saved_prompt_action
            Phases._handoff_if_activation_ended = saved_handoff
            Phases._prompt_granted_move = saved_prompt_granted_move
        end)

        it("prompts the activating owner, naming the activating unit", function()
            State.players.player1.hand = { "Card1", "Card2" }
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")
            local decision_fired = false
            State._decision_auto_resolver = function(d)
                decision_fired = true
                assert.are.equal("relentless_surge", d.type)
                assert.are.equal("player1", d.player_key)
                assert.are.equal("u1", d.context.unit_id)
                return nil -- decline
            end
            Events.fire("on_activation_start", { unit_id = "u1" })
            assert.is_true(decision_fired)
        end)

        it("does not fire for opponent activations", function()
            State.players.player1.hand = { "Card1" }
            make_unit("e1", "player2", "TestUnit")
            setup_activation("e1")
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Events.fire("on_activation_start", { unit_id = "e1" })
            assert.is_false(decision_fired)
        end)

        it("does not prompt when the hand is empty", function()
            State.players.player1.hand = {}
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Events.fire("on_activation_start", { unit_id = "u1" })
            assert.is_false(decision_fired)
        end)

        it("does not enqueue when current_activation is already gone or names a different unit", function()
            State.players.player1.hand = { "Card1" }
            make_unit("u1", "player1", "TestUnit")
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end

            State.current_activation = nil
            Events.fire("on_activation_start", { unit_id = "u1" })
            assert.is_false(decision_fired, "no current_activation at all")

            make_unit("u2", "player1", "TestUnit")
            setup_activation("u2")
            Events.fire("on_activation_start", { unit_id = "u1" })
            assert.is_false(decision_fired, "current_activation names a DIFFERENT unit than the one activating")
        end)

        it("decline changes nothing and chains back to Phases._prompt_action()", function()
            State.players.player1.hand = { "Card1" }
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")
            local prompt_calls = 0
            Phases._prompt_action = function()
                prompt_calls = prompt_calls + 1
            end
            State._decision_auto_resolver = function()
                return nil -- decline
            end
            Events.fire("on_activation_start", { unit_id = "u1" })
            assert.are.equal(1, prompt_calls)
            assert.are.same({ "Card1" }, State.players.player1.hand)
        end)

        it("a discard-failed choice (stale card no longer in hand) changes nothing and re-prompts", function()
            State.players.player1.hand = { "Card1" }
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")
            local prompt_calls = 0
            Phases._prompt_action = function()
                prompt_calls = prompt_calls + 1
            end
            State._decision_auto_resolver = function()
                return { card_name = "NotInHand" }
            end
            Events.fire("on_activation_start", { unit_id = "u1" })
            assert.are.equal(1, prompt_calls)
            assert.are.same({ "Card1" }, State.players.player1.hand)
        end)

        it(
            "a discard pushes a move grant capped at 3 inches for the ACTIVATING unit "
                .. "and _prompt_granted_move's continue reaches finish()",
            function()
                State.players.player1.hand = { "Card1" }
                make_unit("u1", "player1", "TestUnit", { position = { x = 0, y = 0, z = 0 } })
                setup_activation("u1")

                local captured_entry
                local prompt_calls = 0
                Phases._prompt_granted_move = function(entry, continue)
                    captured_entry = entry
                    continue()
                end
                Phases._prompt_action = function()
                    prompt_calls = prompt_calls + 1
                end
                State._decision_auto_resolver = function(d)
                    if d.type == "relentless_surge" then
                        return { card_name = "Card1" }
                    end
                    return nil
                end

                Events.fire("on_activation_start", { unit_id = "u1" })

                assert.is_not_nil(captured_entry)
                assert.are.equal("u1", captured_entry.unit_id, "the grant targets the ACTIVATING unit")
                assert.are.equal("move", captured_entry.action)
                assert.are.equal(3, captured_entry.max_inches)
                assert.are.equal(0, #State.players.player1.hand, "the card was discarded")
                assert.are.equal(1, prompt_calls, "the move-completed path reached _prompt_action via finish()")
            end
        )

        -- =========================================================
        -- Fix round 2, finding 2: Phases._prompt_granted_move is called
        -- DIRECTLY here (see the note above), never through Phases.
        -- _drain_granted_actions -- whose only restore site (phases.lua:
        -- 2799-2800, `Bridge.show_movement_range(act.unit_id)` with NO cap)
        -- is what normally repaints the uncapped circle once a grant
        -- finishes. Without finish() doing this itself, Bridge._movement_
        -- range stays pinned at the grant's 3" cap for the rest of the
        -- activation. The stand-in Phases._prompt_granted_move below
        -- reproduces the ONE side effect of the real function that matters
        -- for this spec (phases.lua:2908's `Bridge.show_movement_range(uid,
        -- entry.max_inches)` capped call) so this spec pins finish()'s own
        -- restore obligation without depending on the real move UI.
        -- =========================================================
        it(
            "restores the movement-range overlay to the activating unit's own (uncapped) SPD after the "
                .. "granted move finishes, instead of leaving it pinned at the grant's 3\" cap",
            function()
                State.players.player1.hand = { "Card1" }
                make_unit("u1", "player1", "TestUnit", { position = { x = 0, y = 0, z = 0 } })
                setup_activation("u1")

                local range_calls = {}
                _G.Bridge = {
                    show_movement_range = function(unit_id, max_inches)
                        table.insert(range_calls, { unit_id = unit_id, max_inches = max_inches })
                    end,
                }
                Phases._prompt_granted_move = function(entry, continue)
                    if Bridge and Bridge.show_movement_range then
                        Bridge.show_movement_range(entry.unit_id, entry.max_inches)
                    end
                    continue()
                end
                Phases._prompt_action = function() end
                State._decision_auto_resolver = function(d)
                    if d.type == "relentless_surge" then
                        return { card_name = "Card1" }
                    end
                    return nil
                end

                Events.fire("on_activation_start", { unit_id = "u1" })

                assert.are.equal(2, #range_calls, "the capped call from _prompt_granted_move, then finish()'s restore")
                assert.are.same(
                    { unit_id = "u1", max_inches = 3 },
                    range_calls[1],
                    "the granted move itself still shows the capped circle while it is up"
                )
                assert.are.same(
                    { unit_id = "u1", max_inches = nil },
                    range_calls[2],
                    "finish() must restore the overlay to the mover's own uncapped SPD once the grant finishes"
                )

                _G.Bridge = nil
            end
        )

        it(
            "the physical discard mirror (Bridge.discard_hand_card_by_name) runs on a real discard, "
                .. "not on decline",
            function()
                make_unit("u1", "player1", "TestUnit", { position = { x = 0, y = 0, z = 0 } })
                setup_activation("u1")
                Phases._prompt_granted_move = function(_entry, continue)
                    continue()
                end
                Phases._prompt_action = function() end

                local discard_calls = {}
                _G.Bridge = {
                    discard_hand_card_by_name = function(pk, card_name)
                        table.insert(discard_calls, { pk = pk, card_name = card_name })
                    end,
                }

                -- Decline first: no physical call.
                State.players.player1.hand = { "Card1" }
                State._decision_auto_resolver = function()
                    return nil
                end
                Events.fire("on_activation_start", { unit_id = "u1" })
                assert.are.equal(0, #discard_calls, "decline must not touch the physical hand")

                -- A real discard: exactly one physical mirror call.
                State._decision_auto_resolver = function(d)
                    if d.type == "relentless_surge" then
                        return { card_name = "Card1" }
                    end
                    return nil
                end
                Events.fire("on_activation_start", { unit_id = "u1" })
                assert.are.equal(1, #discard_calls)
                assert.are.same({ pk = "player1", card_name = "Card1" }, discard_calls[1])

                _G.Bridge = nil
            end
        )

        -- =====================================================
        -- Task 6 review finding 4 (2026-08-05): the whole-branch review's
        -- finding 2 wrapped TWO bare Bridge calls in guarded_bridge_call --
        -- the discard mirror in the callback, and Bridge.show_movement_range
        -- inside finish() -- both on the path to Phases._prompt_action().
        -- Neither had a spec that made the stubbed function throw, so
        -- reverting either wrap left the suite fully green. These two specs
        -- make each Bridge call throw independently and assert the
        -- chain-back to Phases._prompt_action() still runs exactly once.
        -- =====================================================

        it(
            "a fault in Bridge.discard_hand_card_by_name does not block the granted-move setup or the "
                .. "eventual chain-back to Phases._prompt_action() (finding 2 mirror 1, 2026-08-05 "
                .. "whole-branch review guarded_bridge_call)",
            function()
                State.players.player1.hand = { "Card1" }
                make_unit("u1", "player1", "TestUnit", { position = { x = 0, y = 0, z = 0 } })
                setup_activation("u1")

                local captured_entry
                local prompt_calls = 0
                Phases._prompt_granted_move = function(entry, continue)
                    captured_entry = entry
                    continue()
                end
                Phases._prompt_action = function()
                    prompt_calls = prompt_calls + 1
                end

                _G.Bridge = {
                    discard_hand_card_by_name = function()
                        error("mock NRE -- stale card wrapper")
                    end,
                }

                State._decision_auto_resolver = function(d)
                    if d.type == "relentless_surge" then
                        return { card_name = "Card1" }
                    end
                    return nil
                end

                Events.fire("on_activation_start", { unit_id = "u1" })

                _G.Bridge = nil

                assert.are.equal(
                    0,
                    #State.players.player1.hand,
                    "the LOGICAL discard (Phases._discard_from_hand) still happened before the mirror faulted"
                )
                assert.is_not_nil(captured_entry, "the granted-move setup still ran despite the mirror fault")
                assert.are.equal("u1", captured_entry.unit_id)
                assert.are.equal(1, prompt_calls, "the chain-back to _prompt_action still ran exactly once")
            end
        )

        it(
            "a fault in Bridge.show_movement_range inside finish() does not block the chain-back to "
                .. "Phases._prompt_action() (finding 2 mirror 2, 2026-08-05 whole-branch review "
                .. "guarded_bridge_call)",
            function()
                State.players.player1.hand = { "Card1" }
                make_unit("u1", "player1", "TestUnit")
                setup_activation("u1")

                local prompt_calls = 0
                Phases._prompt_action = function()
                    prompt_calls = prompt_calls + 1
                end

                _G.Bridge = {
                    show_movement_range = function()
                        error("mock NRE -- stale unit wrapper")
                    end,
                }

                -- Decline: the callback calls finish() directly, straight
                -- into the guarded Bridge.show_movement_range call, with no
                -- granted-move detour needed to reach it.
                State._decision_auto_resolver = function()
                    return nil
                end

                Events.fire("on_activation_start", { unit_id = "u1" })

                _G.Bridge = nil

                assert.are.equal(
                    1,
                    prompt_calls,
                    "finish() still reached _prompt_action() despite the overlay-restore fault"
                )
            end
        )

        it(
            "hands off via Phases._handoff_if_activation_ended when the move ended the activation "
                .. "(e.g. retaliation), instead of re-prompting",
            function()
                State.players.player1.hand = { "Card1" }
                make_unit("u1", "player1", "TestUnit", { position = { x = 0, y = 0, z = 0 } })
                setup_activation("u1")

                local prompt_calls = 0
                local handoff_calls = {}
                Phases._prompt_granted_move = function(_entry, continue)
                    -- Simulate the granted move killing the mover: the
                    -- activation is gone by the time continue() runs.
                    State.current_activation = nil
                    continue()
                end
                Phases._prompt_action = function()
                    prompt_calls = prompt_calls + 1
                end
                Phases._handoff_if_activation_ended = function(owner)
                    table.insert(handoff_calls, owner)
                    return true
                end

                State._decision_auto_resolver = function(d)
                    if d.type == "relentless_surge" then
                        return { card_name = "Card1" }
                    end
                    return nil
                end
                Events.fire("on_activation_start", { unit_id = "u1" })

                assert.are.same({ "player1" }, handoff_calls, "handoff ran exactly once, for the activating owner")
                assert.are.equal(0, prompt_calls, "the action prompt must NOT be re-raised once the activation ended")
            end
        )

        -- ---------------------------------------------------------------
        -- on_refused / revalidate contracts (G1) -- mirrors the sibling
        -- Phase C tasks, adapted for the bare-Events.fire shape: there is
        -- no done() here, so "advances exactly once" means finish()
        -- (Phases._prompt_action / _handoff_if_activation_ended) runs
        -- exactly once, not a continuation.
        -- ---------------------------------------------------------------

        it("refusal (on_refused) chains back to Phases._prompt_action() exactly once, with no mutation", function()
            State.players.player1.hand = { "Card1" }
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")

            local prompt_calls = 0
            Phases._prompt_action = function()
                prompt_calls = prompt_calls + 1
            end

            -- Simulate a UI hook that fails to render this decision.
            State._on_pending_decision = function(d)
                if d.type == "relentless_surge" then
                    error("UI hook blew up rendering the relentless_surge prompt")
                end
            end

            Events.fire("on_activation_start", { unit_id = "u1" })

            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
            assert.are.equal(1, prompt_calls, "on_refused chained back to _prompt_action exactly once")
            assert.are.same({ "Card1" }, State.players.player1.hand, "on_refused made no mutation")

            State._on_pending_decision = nil
        end)

        it(
            "a promoted relentless_surge prompt is not stranded when later displaced by ANOTHER "
                .. "on_activation_start raiser's bare State.set_pending_decision call (Soul Tethering "
                .. "precedent, legacies.lua:1875 -- fix round 1, finding 1): on_refused must still "
                .. "chain back to Phases._prompt_action()",
            function()
                State.players.player1.hand = { "Card1" }
                make_unit("u1", "player1", "TestUnit", { position = { x = 0, y = 0, z = 0 } })
                setup_activation("u1")

                local prompt_calls = 0
                Phases._prompt_action = function()
                    prompt_calls = prompt_calls + 1
                end

                -- Only Relentless Surge is registered on this event right
                -- now, so this promotes its entry deterministically into
                -- State.pending_decision -- no dependence on Events.fire's
                -- unstable same-priority tie-break (table.sort is not a
                -- stable sort; see the plan's "pin ordering structurally"
                -- warning).
                Events.fire("on_activation_start", { unit_id = "u1" })
                assert.are.equal("relentless_surge", State.pending_decision.type)
                assert.is_true(State.pending_decision._queued)

                -- Simulate the SECOND real on_activation_start raiser (Soul
                -- Tethering, legacies.lua:1875) clobbering the still-live
                -- relentless_surge prompt with a bare State.set_pending_
                -- decision call that has no on_refused of its own -- driven
                -- as a direct call, not a second Events.fire registration,
                -- so the collision is pinned structurally rather than by
                -- event-fire order.
                State.set_pending_decision({ type = "soul_tethering_stub", callback = function() end })

                assert.are.equal(
                    1,
                    prompt_calls,
                    "relentless_surge's on_refused must fire and chain back to Phases._prompt_action() "
                        .. "even though it was clobbered by another raiser before it ever resolved"
                )
                assert.are.same({ "Card1" }, State.players.player1.hand, "the clobbered prompt made no mutation")
                assert.are.equal(0, #State._decision_queue, "nothing left stranded in the queue either")
            end
        )

        it(
            "revalidate silently drops a stale entry (current_activation changed identity) "
                .. "WITHOUT a double handoff",
            function()
                State.players.player1.hand = { "Card1" }
                make_unit("u1", "player1", "TestUnit")
                make_unit("u2", "player1", "TestUnit")
                setup_activation("u1")

                -- Occupy the slot with a different decision first, so the
                -- relentless_surge entry QUEUES instead of promoting
                -- synchronously.
                State.set_pending_decision({
                    type = "blocker",
                    context = {},
                    callback = function() end,
                })

                local prompt_calls = 0
                local handoff_calls = 0
                Phases._prompt_action = function()
                    prompt_calls = prompt_calls + 1
                end
                Phases._handoff_if_activation_ended = function()
                    handoff_calls = handoff_calls + 1
                    return true
                end

                Events.fire("on_activation_start", { unit_id = "u1" })
                assert.are.equal(1, #State._decision_queue, "queued behind the blocker")
                assert.are.equal("relentless_surge", State._decision_queue[1].type)

                -- The activation this trigger was scoped to changes identity
                -- (a different unit activates) before the queue ever
                -- promotes it.
                setup_activation("u2")

                -- Resolve the blocker: its trailing drain tries to promote
                -- the queued relentless_surge entry, whose revalidate must
                -- now fail.
                State.resolve_decision(nil)

                assert.is_nil(State.pending_decision, "the stale entry was dropped, not shown")
                assert.are.equal(
                    0,
                    prompt_calls,
                    "finish() must NOT run for a silently-dropped stale entry -- whoever changed "
                        .. "current_activation already owns the handoff; running it again here "
                        .. "would double-advance the turn"
                )
                assert.are.equal(0, handoff_calls)
            end
        )
    end)

    -- =========================================================
    -- 4. Call the Fallen (C2, Phase C reactive-prompt rewrite)
    --
    -- Fixtures use REAL production CARD_DB entries (require("cards") loads
    -- the generated database, not a mock) rather than fabricated ones --
    -- see the "Fixture Shape Must Match CARD_DB" lesson: a hand-rolled
    -- `faction = "Fallen"` fixture (the OLD version of this test) would
    -- hide the exact G5 bug this rewrite fixes (Fallen is a subtype, never
    -- a faction). Real cards used:
    --   Stitched Corpse        unit / basic  / subtypes {Fallen, Stitched}
    --   Fleshripper             unit / elite  / subtypes {Fallen, Stitched}
    --   Disciple of Anush-Vah   unit / basic  / subtypes {Human}            (Legion, NOT Fallen)
    --   Thrice Murdered         unit / (nil)  / subtypes {Fallen, Spirit, Unique} (not basic/elite)
    --   Vorendal, the Dreadheart seeker / legendary / subtypes {Fallen}     (not a unit)
    -- =========================================================

    describe("Call the Fallen", function()
        local saved_bridge

        before_each(function()
            Legacies.register("player1", "Call the Fallen")
            -- Defensive: this file never requires "bridge", but busted runs
            -- every spec file in one process, so a prior file (bridge_spec.lua)
            -- can leave _G.Bridge pointing at the REAL module. Nil it by
            -- default so a stray guarded `if Bridge and Bridge.X then` call
            -- can never reach live TTS APIs from these tests; individual
            -- physical-mirror tests install their own stub locally.
            saved_bridge = _G.Bridge
            _G.Bridge = nil
        end)

        after_each(function()
            _G.Bridge = saved_bridge
        end)

        -- ---------------------------------------------------------------
        -- Trigger gate (G6): "whenever YOU defeat an enemy" gates on
        -- data.killer_owner == player_key, never data.owner ~= player_key
        -- (the old, wrong gate -- it fired on ANY enemy death, including
        -- one this player had nothing to do with).
        -- ---------------------------------------------------------------

        it("fires when killer_owner == player_key and the defeated unit is an enemy", function()
            State.players.player1.deck = { "Stitched Corpse" }
            local decision_fired = false
            State._decision_auto_resolver = function(d)
                decision_fired = true
                assert.are.equal("call_the_fallen", d.type)
                return nil
            end
            Events.fire("on_unit_defeated", {
                unit_id = "e1",
                owner = "player2",
                killer_owner = "player1",
                card_name = "TestUnit",
            })
            assert.is_true(decision_fired)
        end)

        it("does not fire when killer_owner belongs to a different player (enemy died to its own action)", function()
            State.players.player1.deck = { "Stitched Corpse" }
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            -- An enemy (player2) unit died, killed by ANOTHER player2 unit
            -- (its own Death Throes chain) -- the old `data.owner ==
            -- player_key then return` gate would have wrongly fired here
            -- for player1 since data.owner ("player2") ~= "player1".
            Events.fire("on_unit_defeated", {
                unit_id = "e1",
                owner = "player2",
                killer_owner = "player2",
                card_name = "TestUnit",
            })
            assert.is_false(decision_fired)
        end)

        it("does not fire when killer_owner is nil (the killer also died)", function()
            State.players.player1.deck = { "Stitched Corpse" }
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Events.fire("on_unit_defeated", {
                unit_id = "e1",
                owner = "player2",
                killer_owner = nil,
                card_name = "TestUnit",
            })
            assert.is_false(decision_fired)
        end)

        it("does not fire when you defeat your own unit, even if killer_owner == player_key", function()
            State.players.player1.deck = { "Stitched Corpse" }
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            -- Friendly fire / self-damage: killer_owner happens to equal
            -- player_key too, but the defeated unit is player1's OWN --
            -- never "defeating an enemy".
            Events.fire("on_unit_defeated", {
                unit_id = "a1",
                owner = "player1",
                killer_owner = "player1",
                card_name = "TestUnit",
            })
            assert.is_false(decision_fired)
        end)

        -- ---------------------------------------------------------------
        -- Deck filter (G5): card.subtypes scan, never card.faction.
        -- ---------------------------------------------------------------

        it("matches a basic Fallen unit by subtype", function()
            State.players.player1.deck = { "Disciple of Anush-Vah", "Stitched Corpse" }
            local matches = nil
            State._decision_auto_resolver = function(d)
                matches = d.context.matches
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.are.same({ "Stitched Corpse" }, matches)
        end)

        it("matches an elite Fallen unit by subtype", function()
            State.players.player1.deck = { "Fleshripper" }
            local matches = nil
            State._decision_auto_resolver = function(d)
                matches = d.context.matches
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.are.same({ "Fleshripper" }, matches)
        end)

        it("excludes a Legion card without the Fallen subtype (pins the G5 fix)", function()
            -- Disciple of Anush-Vah is Legion of the Fallen faction but its
            -- subtypes are {"Human"} -- the OLD `string.find(card.faction,
            -- "Fallen")` bug would have matched this (and all 36 Legion
            -- cards); the subtype scan must not.
            State.players.player1.deck = { "Disciple of Anush-Vah" }
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.is_false(decision_fired)
        end)

        it("excludes a Fallen unit that is not basic/elite rank", function()
            -- Thrice Murdered: unit, subtypes include Fallen, but rank is
            -- nil (neither "basic" nor "elite").
            State.players.player1.deck = { "Thrice Murdered" }
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.is_false(decision_fired)
        end)

        it("excludes a Fallen card that is not a unit", function()
            -- Vorendal, the Dreadheart: seeker, subtypes include Fallen,
            -- rank "legendary" -- card_type ~= "unit" must exclude it.
            State.players.player1.deck = { "Vorendal, the Dreadheart" }
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.is_false(decision_fired)
        end)

        it("does not fire when the deck has zero matches", function()
            State.players.player1.deck = { "Disciple of Anush-Vah", "Thrice Murdered" }
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.is_false(decision_fired)
        end)

        -- ---------------------------------------------------------------
        -- De-duplication (fix round 1, finding 3): matches is a per-copy
        -- deck scan, so duplicate copies of the same card would otherwise
        -- fill the 6-slot picker (SWIFT_REACTION_MAX_SLOTS, ui.lua:1501)
        -- and crowd out a distinct, legal search target -- while three of
        -- those slots resolve to the exact same name. Card text lets the
        -- player search the WHOLE deck, so a legal choice being unpickable
        -- because of same-name crowding is a real defect.
        -- ---------------------------------------------------------------

        it("de-duplicates matches by name so duplicate copies do not crowd out a distinct legal choice", function()
            -- 3x Stitched Corpse, 2x Fleshripper, 1x Dead-at-Arms, 1x
            -- Deadeye Archer -- 7 total copies across 4 distinct legal
            -- names (all real basic/elite Fallen unit cards). Without
            -- de-duplication this is 7 entries and the picker's 6-slot cap
            -- (ui.lua:1619) would silently drop the 7th -- and worse, 3
            -- slots would show the identical "Stitched Corpse" name.
            State.players.player1.deck = {
                "Stitched Corpse",
                "Stitched Corpse",
                "Fleshripper",
                "Dead-at-Arms",
                "Stitched Corpse",
                "Fleshripper",
                "Deadeye Archer",
            }
            local matches = nil
            State._decision_auto_resolver = function(d)
                matches = d.context.matches
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.are.same(
                { "Stitched Corpse", "Fleshripper", "Dead-at-Arms", "Deadeye Archer" },
                matches,
                "one entry per distinct name, in first-occurrence deck order, all 4 distinct legal choices present"
            )
        end)

        it("revalidate also de-duplicates the rebuilt matches list", function()
            make_unit("killer", "player1", "TestUnit", {})
            make_unit("victim", "player2", "TestUnit", { health = 5 })
            State.players.player1.deck = { "Stitched Corpse" }

            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", "killer", function() end)

            local entry = State.pending_decision
            assert.is_not_nil(entry)

            -- Deck changes to contain duplicate copies before promotion.
            State.players.player1.deck = { "Fleshripper", "Fleshripper", "Fleshripper" }
            local ok = entry.revalidate(entry)
            assert.is_true(ok)
            assert.are.same({ "Fleshripper" }, entry.context.matches, "revalidate's rebuilt list is de-duplicated too")
        end)

        -- ---------------------------------------------------------------
        -- Resolution: pick / decline / invalid choice.
        -- ---------------------------------------------------------------

        it("picking a match removes it from deck, adds it to hand, and shuffles the deck", function()
            State.players.player1.deck = { "Stitched Corpse", "Filler1", "Filler2" }
            local saved_shuffle = Phases._shuffle_deck
            local shuffle_calls = 0
            Phases._shuffle_deck = function(pk)
                shuffle_calls = shuffle_calls + 1
                saved_shuffle(pk)
            end

            State._decision_auto_resolver = function()
                return { card_name = "Stitched Corpse" }
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            Phases._shuffle_deck = saved_shuffle

            assert.are.equal(1, shuffle_calls, "Phases._shuffle_deck ran exactly once")
            local found_in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Stitched Corpse" then
                    found_in_hand = true
                end
            end
            assert.is_true(found_in_hand)
            local still_in_deck = false
            for _, c in ipairs(State.players.player1.deck) do
                if c == "Stitched Corpse" then
                    still_in_deck = true
                end
            end
            assert.is_false(still_in_deck)
        end)

        it("declining (nil choice) leaves deck and hand unchanged", function()
            State.players.player1.deck = { "Stitched Corpse" }
            State.players.player1.hand = {}
            State._decision_auto_resolver = function()
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.are.same({ "Stitched Corpse" }, State.players.player1.deck)
            assert.are.same({}, State.players.player1.hand)
        end)

        it("declining (no card_name field) leaves deck and hand unchanged", function()
            State.players.player1.deck = { "Stitched Corpse" }
            State.players.player1.hand = {}
            State._decision_auto_resolver = function()
                return {}
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.are.same({ "Stitched Corpse" }, State.players.player1.deck)
            assert.are.same({}, State.players.player1.hand)
        end)

        it("declining via the literal HUD value 'decline' (bare string) does not throw (round 1, finding 4)", function()
            -- DECISION_BTN_CHOICES.call_the_fallen = { "decline" } (ui.lua
            -- ~1883) -- onDecisionBtn1 resolves the REAL decision with the
            -- bare STRING "decline", never nil and never {} (the only two
            -- decline shapes the specs above exercise). The callback's
            -- guard `not choice.card_name` indexes a string via Lua's
            -- string-library __index metatable, which returns nil for an
            -- unrecognized field rather than throwing -- but no spec
            -- previously fed the engine callback the actual value the UI
            -- emits. Routed through the REAL async pipeline
            -- (Combat.apply_damage + Combat.process_defeat) so that if
            -- this string-indexing assumption is ever wrong under
            -- MoonSharp, this test observes exactly the failure mode the
            -- finding describes: the callback throws inside
            -- State.resolve_decision's pcall boundary, done() never fires,
            -- and the on_unit_defeated drain never advances (completed
            -- stays 0, the unit is never finalized).
            make_unit("killer", "player1", "TestUnit", {})
            make_unit("victim", "player2", "TestUnit", { health = 5 })
            State.players.player1.deck = { "Stitched Corpse" }
            State.players.player1.hand = {}

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", "killer", function()
                completed = completed + 1
            end)

            local entry = State.pending_decision
            assert.is_not_nil(entry)
            assert.are.equal("call_the_fallen", entry.type)

            local ok, err = pcall(function()
                State.resolve_decision("decline")
            end)
            assert.is_true(ok, "resolving with the literal HUD value 'decline' must not throw: " .. tostring(err))

            assert.are.equal(1, completed, "on_complete fired exactly once -- the drain was not frozen")
            assert.are.same({ "Stitched Corpse" }, State.players.player1.deck, "declining made no deck change")
            assert.are.same({}, State.players.player1.hand, "declining made no hand change")
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
            assert.is_nil(State.units["victim"], "the defeat still finalized")
        end)

        it("an invalid choice (card_name not in matches) makes no change", function()
            State.players.player1.deck = { "Stitched Corpse" }
            State.players.player1.hand = {}
            State._decision_auto_resolver = function()
                return { card_name = "Not A Real Match" }
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            assert.are.same({ "Stitched Corpse" }, State.players.player1.deck)
            assert.are.same({}, State.players.player1.hand)
        end)

        it("reveals the picked card via printToAll", function()
            local saved_print = _G.printToAll
            local revealed = nil
            _G.printToAll = function(msg)
                revealed = msg
            end
            State.players.player1.deck = { "Stitched Corpse" }
            State._decision_auto_resolver = function()
                return { card_name = "Stitched Corpse" }
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            _G.printToAll = saved_print
            assert.is_not_nil(revealed)
            assert.truthy(revealed:find("Stitched Corpse"))
        end)

        -- ---------------------------------------------------------------
        -- G2 continuation shape: routed through the REAL async pipeline
        -- (Combat.apply_damage + Combat.process_defeat with an on_complete),
        -- exercising the on_unit_defeated continuations channel and the
        -- on_refused / revalidate contracts (G1) that only exist on that
        -- path -- mirrors Death's Whisper's own G2 block above.
        -- ---------------------------------------------------------------

        it("pushes run(done) onto data.continuations instead of raising bare, when the caller supports it", function()
            make_unit("killer", "player1", "TestUnit", {})
            make_unit("victim", "player2", "TestUnit", { health = 5 })
            State.players.player1.deck = { "Stitched Corpse" }

            local captured_count = nil
            Events.on("on_unit_defeated", function(data)
                if data.continuations then
                    captured_count = #data.continuations
                end
            end, { source_id = "test:call_the_fallen_continuations_probe", priority = 4 })

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                killer_owner = "player1",
                card_name = "TestUnit",
                continuations = {},
            })

            assert.are.equal(1, captured_count)
        end)

        it("revalidate drops a stale entry when matches empty before promotion, without stranding done()", function()
            make_unit("killer", "player1", "TestUnit", {})
            make_unit("victim", "player2", "TestUnit", { health = 5 })
            State.players.player1.deck = { "Stitched Corpse" }

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", "killer", function()
                completed = completed + 1
            end)

            local entry = State.pending_decision
            assert.is_not_nil(entry)
            assert.are.equal("call_the_fallen", entry.type)

            -- The deck's only match leaves before this entry is promoted
            -- (e.g. another effect drew it away).
            State.players.player1.deck = {}
            local ok = entry.revalidate(entry)
            assert.is_false(ok)
            assert.are.equal(1, completed, "the continuation still advanced exactly once")

            -- A second revalidate / on_refused / callback must not re-advance
            -- (one-shot guard, same shape as Death's Whisper's finding 2).
            entry.on_refused()
            entry.callback(nil)
            assert.are.equal(1, completed)
        end)

        it("revalidate updates the matches the callback validates against (no stale-closure bug)", function()
            make_unit("killer", "player1", "TestUnit", {})
            make_unit("victim", "player2", "TestUnit", { health = 5 })
            State.players.player1.deck = { "Stitched Corpse" }

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", "killer", function()
                completed = completed + 1
            end)

            local entry = State.pending_decision
            assert.is_not_nil(entry)
            assert.are.same({ "Stitched Corpse" }, entry.context.matches)

            -- Deck changes between enqueue and promotion: Stitched Corpse
            -- leaves, Fleshripper (a DIFFERENT valid match, not in the
            -- ORIGINAL matches list) arrives. If the callback validated
            -- against a stale pre-revalidate closure, picking Fleshripper
            -- below would be wrongly rejected as "not in matches".
            State.players.player1.deck = { "Fleshripper" }
            local ok = entry.revalidate(entry)
            assert.is_true(ok)
            assert.are.same({ "Fleshripper" }, entry.context.matches)

            entry.callback({ card_name = "Fleshripper" })

            assert.are.equal(1, completed)
            local found = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Fleshripper" then
                    found = true
                end
            end
            assert.is_true(found, "Fleshripper (validated against the REVALIDATED list) was added to hand")
        end)

        it("refusal (on_refused) calls done() exactly once and the defeat still completes, with no mutation", function()
            make_unit("killer", "player1", "TestUnit", {})
            make_unit("victim", "player2", "TestUnit", { health = 5 })
            State.players.player1.deck = { "Stitched Corpse" }
            State.players.player1.hand = {}

            local captured_count = nil
            Events.on("on_unit_defeated", function(data)
                if data.continuations then
                    captured_count = #data.continuations
                end
            end, { source_id = "test:call_the_fallen_continuations_probe2", priority = 4 })

            -- Simulate a UI hook that fails to render this decision
            -- (mirrors Death's Whisper's own on_refused spec -- the only way
            -- to exercise the on_refused contract at the engine level).
            State._on_pending_decision = function(d)
                if d.type == "call_the_fallen" then
                    error("UI hook blew up rendering the call_the_fallen prompt")
                end
            end

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", "killer", function()
                completed = completed + 1
            end)

            assert.are.equal(1, captured_count, "Call the Fallen queued a continuation (G2 shape)")
            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
            assert.are.same({ "Stitched Corpse" }, State.players.player1.deck, "on_refused made no mutation")
            assert.are.same({}, State.players.player1.hand)
            assert.is_nil(State.units["victim"], "the defeat still finalized (unit removed)")

            State._on_pending_decision = nil
        end)

        -- ---------------------------------------------------------------
        -- Physical mirror (Bridge.take_deck_card_to_hand + Bridge.shuffle_deck).
        -- ---------------------------------------------------------------

        it("calls Bridge.take_deck_card_to_hand then Bridge.shuffle_deck when a card is picked", function()
            local calls = {}
            _G.Bridge = {
                take_deck_card_to_hand = function(pk, card_name, cb)
                    table.insert(calls, { "take", pk, card_name })
                    if cb then
                        cb(true)
                    end
                end,
                shuffle_deck = function(pk)
                    table.insert(calls, { "shuffle", pk })
                end,
            }

            State.players.player1.deck = { "Stitched Corpse" }
            State._decision_auto_resolver = function()
                return { card_name = "Stitched Corpse" }
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.are.equal(2, #calls)
            assert.are.same({ "take", "player1", "Stitched Corpse" }, calls[1])
            assert.are.same({ "shuffle", "player1" }, calls[2])
        end)

        it("does not touch Bridge when the decision is declined", function()
            local calls = {}
            _G.Bridge = {
                take_deck_card_to_hand = function(pk, card_name, cb)
                    table.insert(calls, { "take", pk, card_name })
                    if cb then
                        cb(true)
                    end
                end,
                shuffle_deck = function(pk)
                    table.insert(calls, { "shuffle", pk })
                end,
            }

            State.players.player1.deck = { "Stitched Corpse" }
            State._decision_auto_resolver = function()
                return nil
            end
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.are.equal(0, #calls)
        end)

        it(
            "on failure, undoes the hand mutation, restores the deck, and resyncs via "
                .. "Bridge.shuffle_deck (fix round 2, finding: repair path, supersedes round 1 finding 2)",
            function()
                -- Bridge.take_deck_card_to_hand's real signature is
                -- callback(success, reason) (bridge.lua:965/970) -- on
                -- failure (physical Nickname mismatch, card not physically
                -- present, etc.) round 1's fix stopped calling
                -- Bridge.shuffle_deck at all, which avoided the
                -- "duplicate card in deck AND hand" corruption but left a
                -- PERMANENT desync with no repair path: the logical deck
                -- has N-1 cards in a freshly-shuffled order (Phases.
                -- _shuffle_deck already ran before the physical mirror,
                -- per G1 ordering), the logical hand has a card the
                -- physical hand never received, and the physical deck
                -- still has N cards including the very card the player
                -- now believes is in hand. The next Bridge.draw_card pops
                -- logical deck[1] but physically takes a DIFFERENT card,
                -- silently (bridge.lua:268/670-676) -- and the next
                -- shuffle_deck from ANY source then resyncs the card back
                -- into the logical deck while it is ALSO still in hand
                -- (round 1 finding 2's bug, only deferred, not fixed).
                --
                -- Round 2's safe repair: on failure, undo OUR OWN logical
                -- hand mutation, put the card back in the logical deck,
                -- THEN call Bridge.shuffle_deck anyway -- the physical
                -- deck still holds the card (the take failed), so the
                -- resync (bridge.lua:611) converges both sides back to a
                -- single consistent state instead of leaving them split.
                local calls = {}
                _G.Bridge = {
                    take_deck_card_to_hand = function(pk, card_name, cb)
                        table.insert(calls, { "take", pk, card_name })
                        if cb then
                            cb(false, "physical Nickname mismatch")
                        end
                    end,
                    shuffle_deck = function(pk)
                        table.insert(calls, { "shuffle", pk })
                    end,
                }

                State.players.player1.deck = { "Stitched Corpse" }
                State.players.player1.hand = {}
                State._decision_auto_resolver = function()
                    return { card_name = "Stitched Corpse" }
                end
                Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

                assert.are.equal(2, #calls, "a failed take must still be followed by a repair shuffle_deck")
                assert.are.same({ "take", "player1", "Stitched Corpse" }, calls[1])
                assert.are.same({ "shuffle", "player1" }, calls[2])

                local found_in_hand = false
                for _, c in ipairs(State.players.player1.hand) do
                    if c == "Stitched Corpse" then
                        found_in_hand = true
                    end
                end
                assert.is_false(
                    found_in_hand,
                    "the hand mutation was undone -- the physical hand never actually received the card"
                )

                local found_in_deck = false
                for _, c in ipairs(State.players.player1.deck) do
                    if c == "Stitched Corpse" then
                        found_in_deck = true
                    end
                end
                assert.is_true(
                    found_in_deck,
                    "the card is logically back in the deck, converging with the physical side"
                )
            end
        )

        -- =================================================================
        -- Consolidated fix wave (2026-08-04) findings 2 and 3.
        --
        -- Finding 3 history (superseded, kept for context): the "converges"
        -- claim in this describe block used to be FALSE in one specific
        -- case -- when the failure came from Bridge.take_deck_card_to_hand's
        -- OWN rollback sub-path, Bridge.shuffle_deck could in principle run
        -- while a destroy+respawn rebuild was still in flight, falling
        -- through to a LOGICAL-ONLY Fisher-Yates with no relationship to the
        -- real physical order. Simplification wave (2026-08-04): the
        -- destroy+respawn rebuild is gone -- Bridge._reinsert_taken_card_
        -- into_deck now does a single synchronous `deck.putObject(card)`
        -- (live-verified), so the deck object is never destroyed and
        -- Bridge._resolve_deck can always find it; "converges" is true for
        -- the simple reason that nothing was ever mid-flight to diverge
        -- from. This block only proves the CALL SITE here behaves correctly
        -- given a success/failure signal from `Bridge.take_deck_card_to_hand`.
        -- =================================================================

        it(
            "on failure, does NOT put the card back on the deck when the hand-removal loop finds "
                .. "nothing to remove (consolidated fix wave finding 2 -- the card may have been "
                .. "played or discarded in the window between the logical hand mutation and this "
                .. "async failure callback)",
            function()
                local calls = {}
                _G.Bridge = {
                    take_deck_card_to_hand = function(pk, card_name, cb)
                        table.insert(calls, { "take", pk, card_name })
                        -- Simulate the player playing/discarding the exact
                        -- card from hand during the async window BEFORE the
                        -- failure reports -- by the time this fires, the
                        -- removal loop below must find nothing.
                        local hand = State.players.player1.hand
                        for i = #hand, 1, -1 do
                            if hand[i] == card_name then
                                table.remove(hand, i)
                            end
                        end
                        if cb then
                            cb(false, "physical Nickname mismatch")
                        end
                    end,
                    shuffle_deck = function(pk)
                        table.insert(calls, { "shuffle", pk })
                    end,
                }

                State.players.player1.deck = { "Stitched Corpse" }
                State.players.player1.hand = {}
                State._decision_auto_resolver = function()
                    return { card_name = "Stitched Corpse" }
                end
                Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

                assert.are.equal(2, #calls, "take, then the repair shuffle -- unchanged from the success path")
                assert.are.same({ "shuffle", "player1" }, calls[2])

                local count_in_deck = 0
                for _, c in ipairs(State.players.player1.deck) do
                    if c == "Stitched Corpse" then
                        count_in_deck = count_in_deck + 1
                    end
                end
                assert.are.equal(
                    0,
                    count_in_deck,
                    "the removal loop found nothing to undo, so nothing should have been put back -- "
                        .. "doing so anyway would create a phantom logical copy that does not exist physically"
                )
            end
        )

        it(
            "a fault IN the physical mirror itself does not strand done() (re-ruling wave R1/R4: "
                .. "synchronous pcall-wrapped mirror, symmetric with Death's Whisper's own version of "
                .. "this spec)",
            function()
                make_unit("killer", "player1", "TestUnit", {})
                make_unit("victim", "player2", "TestUnit", { health = 5 })
                State.players.player1.deck = { "Stitched Corpse" }
                State.players.player1.hand = {}

                -- The real Bridge.take_deck_card_to_hand can fault with a
                -- CLR NullReferenceException on a stale deck wrapper
                -- (Bridge._resolve_deck -> _try_zone_scan's `obj.type`
                -- read, hardened in re-ruling wave R2 but still not
                -- something a spec can fake for a genuine pcall-bypassing
                -- CLR fault). A plain Lua error exercises the same
                -- property this spec pins: a fault IN the mirror must
                -- never strand done().
                _G.Bridge = {
                    take_deck_card_to_hand = function()
                        error("simulated fault resolving the destroyed/respawned deck")
                    end,
                    shuffle_deck = function() end,
                }

                State._decision_auto_resolver = function()
                    return { card_name = "Stitched Corpse" }
                end

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", "killer", function()
                    completed = completed + 1
                end)

                assert.are.equal(1, completed, "on_complete must fire exactly once even though the mirror faulted")
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
                assert.is_nil(State.units["victim"], "the defeat still finalized despite the mirror's fault")
                -- The logical mutation (which must happen before the
                -- mirror attempt, same as Death's Whisper) still took
                -- effect.
                local found = false
                for _, c in ipairs(State.players.player1.hand) do
                    if c == "Stitched Corpse" then
                        found = true
                    end
                end
                assert.is_true(found, "the logical hand mutation took effect despite the mirror's fault")
            end
        )

        -- ---------------------------------------------------------------
        -- Joint prompt: Death's Whisper AND Call the Fallen on ONE defeat
        -- must serialize through State.enqueue_decision, not race for the
        -- single pending_decision slot.
        -- ---------------------------------------------------------------

        it("Death's Whisper and Call the Fallen both fire on one defeat, serialize, and it completes once", function()
            Legacies.register("player1", "Death's Whisper")

            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")

            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 5,
            })
            State.players.player1.deck = { "TopCard", "Stitched Corpse" }

            local seen_types = {}
            State._decision_auto_resolver = function(d)
                table.insert(seen_types, d.type)
                if d.type == "deaths_whisper" then
                    return { place = "top" }
                elseif d.type == "call_the_fallen" then
                    return { card_name = "Stitched Corpse" }
                end
                return nil
            end

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            -- "bearer" both carries Death's Whisper AND is the killer
            -- (so killer_owner == "player1" for Call the Fallen).
            Combat.process_defeat("victim", "bearer", function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "the defeat completed exactly once")
            -- S66 (G3, section 14.4): two triggers of ONE owner on one defeat
            -- raise the owner's `concurrent_trigger_order` prompt first; the
            -- auto-resolver's nil keeps the default order and both still show.
            assert.are.equal(3, #seen_types, "the order prompt, then both prompts were shown")
            assert.are.equal("concurrent_trigger_order", seen_types[1])
            local has_dw, has_ctf = false, false
            for _, t in ipairs(seen_types) do
                if t == "deaths_whisper" then
                    has_dw = true
                end
                if t == "call_the_fallen" then
                    has_ctf = true
                end
            end
            assert.is_true(has_dw, "Death's Whisper prompt was answered")
            assert.is_true(has_ctf, "Call the Fallen prompt was answered")
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
            local found = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Stitched Corpse" then
                    found = true
                end
            end
            assert.is_true(found, "Call the Fallen's pick landed in hand")
        end)
    end)

    -- =========================================================
    -- 5. Hammerhaft's Heritage
    -- =========================================================

    describe("Hammerhaft's Heritage", function()
        before_each(function()
            Legacies.register("player1", "Hammerhaft's Heritage")
        end)

        -- 🔴 S43 / CA-50 MOVED BOTH HALVES. The card reads "whenever you PLAY an
        -- item, you MAY draw" / "whenever an item you own is DESTROYED, gain
        -- echo", and the engine's two emitters fire on every non-relic registry
        -- call -- of 30 production sites only 4 are plays and 3 are destroys.
        -- Both handlers are now gated on `data.reason`, so these payloads carry
        -- one; and the draw is a PROMPT, so the seat is asked before it draws.
        it("draws a card when an item is PLAYED, once the seat says yes", function()
            State.players.player1.deck = { "TopCard", "SecondCard" }
            State.players.player1.hand = {}
            Events.fire("on_item_equipped", {
                unit_id = "u1",
                item_name = "Sword",
                owner = "player1",
                reason = "play",
            })
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "the 'may' is a real choice -- the seat is prompted, not drawn for"
            )
            assert.are.equal(0, #State.players.player1.hand, "and nothing moves until it answers")

            State.resolve_decision({ draw = true })

            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("TopCard", State.players.player1.hand[1])
        end)

        it("draws nothing when the seat declines", function()
            State.players.player1.deck = { "TopCard", "SecondCard" }
            State.players.player1.hand = {}
            Events.fire("on_item_equipped", {
                unit_id = "u1",
                item_name = "Sword",
                owner = "player1",
                reason = "play",
            })

            State.resolve_decision({ draw = false })

            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(2, #State.players.player1.deck)
        end)

        it("an equip that is NOT a play raises nothing at all", function()
            State.players.player1.deck = { "TopCard", "SecondCard" }
            State.players.player1.hand = {}
            Events.fire("on_item_equipped", {
                unit_id = "u1",
                item_name = "Sword",
                owner = "player1",
                reason = "rollback",
            })
            assert.is_nil(State.pending_decision, "a refused swap's rollback re-equip is not playing an item")
            assert.are.equal(0, #State.players.player1.hand)
        end)

        it("gains echo equal to item cost when item destroyed", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Fancy Sword"] = { card_type = "attachment", echo_cost = 3 }

            State.players.player1.echo = 5
            Events.fire("on_item_destroyed", {
                unit_id = "u1",
                item_name = "Fancy Sword",
                owner = "player1",
                reason = "destroy",
            })
            assert.are.equal(8, State.players.player1.echo)

            CARD_DB = saved_db
        end)

        it("gains nothing when the item was merely RETURNED to the deck", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Fancy Sword"] = { card_type = "attachment", echo_cost = 3 }

            State.players.player1.echo = 5
            Events.fire("on_item_destroyed", {
                unit_id = "u1",
                item_name = "Fancy Sword",
                owner = "player1",
                reason = "returned",
            })
            assert.are.equal(5, State.players.player1.echo, "Barter's swap destroys nothing")

            CARD_DB = saved_db
        end)

        it("does not trigger for opponent items", function()
            State.players.player1.deck = { "TopCard" }
            State.players.player1.hand = {}
            Events.fire("on_item_equipped", {
                unit_id = "u1",
                item_name = "Sword",
                owner = "player2",
                reason = "play",
            })
            assert.are.equal(0, #State.players.player1.hand)
            assert.is_nil(State.pending_decision)
        end)
    end)

    -- =========================================================
    -- 6. Liastrum Transmuter
    -- =========================================================

    describe("Liastrum Transmuter", function()
        before_each(function()
            Legacies.register("player1", "Liastrum Transmuter")
        end)

        -- ---------------------------------------------------------------
        -- Gate / list-building logic. Sync-fallback (bare Events.fire, no
        -- data.continuations), exercised via State._decision_auto_resolver
        -- -- mirrors the non-G2 half of Call the Fallen's spec block.
        -- ---------------------------------------------------------------

        it("does not fire when killer_owner is a different player (G6)", function()
            State.players.player1.echo = 10
            State.players.player1.hand = { "Barter" }
            make_unit("e1", "player2", "Footman")
            setup_activation("u1")

            local fired = false
            State._decision_auto_resolver = function()
                fired = true
                return nil
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player2" })

            assert.is_false(fired, "a kill this player had nothing to do with must not offer the discount")
        end)

        it("does not fire on a self-kill (defeated unit owned by the same player)", function()
            State.players.player1.echo = 10
            State.players.player1.hand = { "Barter" }
            make_unit("e1", "player1", "Footman")
            setup_activation("u1")

            local fired = false
            State._decision_auto_resolver = function()
                fired = true
                return nil
            end

            -- Degenerate case: killer_owner also reads player1, but the
            -- defeated unit is player1's own -- never "defeating an enemy".
            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player1", killer_owner = "player1" })

            assert.is_false(fired)
        end)

        it("does not fire with no current_activation (G6 nil guard)", function()
            State.players.player1.echo = 10
            State.players.player1.hand = { "Barter" }
            make_unit("e1", "player2", "Footman")
            State.current_activation = nil

            local fired = false
            State._decision_auto_resolver = function()
                fired = true
                return nil
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.is_false(fired, "the card is scoped to ONCE PER ACTIVATION -- no activation, no trigger")
        end)

        it("offers discounted spell play on enemy defeat", function()
            State.players.player1.echo = 5
            State.players.player1.hand = { "Liastrum Discharge" }
            make_unit("u1", "player1", "Footman")
            make_unit("e1", "player2", "Footman")
            setup_activation("u1")

            local offered = nil
            State._decision_auto_resolver = function(d)
                offered = d.context.playable
                return nil -- decline
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.is_truthy(offered)
            assert.are.same({ "Liastrum Discharge" }, offered)
        end)

        it("excludes a spell that's unaffordable even at the discount", function()
            -- Unmake: echo_cost 5, discounted to 3. Echo 2 can't cover it.
            State.players.player1.echo = 2
            State.players.player1.hand = { "Unmake" }
            make_unit("u1", "player1", "Footman")
            make_unit("e1", "player2", "Footman")
            setup_activation("u1")

            local fired = false
            State._decision_auto_resolver = function()
                fired = true
                return nil
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.is_false(fired, "no playable spell in hand -- must not prompt at all")
        end)

        it("includes a spell exactly affordable at the discounted cost", function()
            State.players.player1.echo = 3
            State.players.player1.hand = { "Unmake" }
            make_unit("u1", "player1", "Footman")
            make_unit("e1", "player2", "Footman")
            setup_activation("u1")

            local offered = nil
            State._decision_auto_resolver = function(d)
                offered = d.context.playable
                return nil
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.are.same({ "Unmake" }, offered)
        end)

        it("is once per activation", function()
            State.players.player1.echo = 10
            State.players.player1.hand = { "Liastrum Discharge" }
            make_unit("u1", "player1", "Footman")
            make_unit("e1", "player2", "Footman")
            make_unit("e2", "player2", "Footman")
            setup_activation("u1")

            local call_count = 0
            State._decision_auto_resolver = function()
                call_count = call_count + 1
                State.current_activation._liastrum_used = true
                return nil
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
            Events.fire("on_unit_defeated", { unit_id = "e2", owner = "player2", killer_owner = "player1" })

            assert.are.equal(1, call_count)
        end)

        it("decline leaves echo untouched and does not spend the once-per-activation flag", function()
            State.players.player1.echo = 5
            State.players.player1.hand = { "Liastrum Discharge" }
            make_unit("u1", "player1", "Footman")
            make_unit("e1", "player2", "Footman")
            setup_activation("u1")

            State._decision_auto_resolver = function()
                return nil -- decline
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.are.equal(5, State.players.player1.echo)
            assert.is_falsy(
                State.current_activation._liastrum_used,
                "declining is not playing a spell -- the once-per-activation privilege stays unused"
            )
            assert.are.same({ "Liastrum Discharge" }, State.players.player1.hand)
        end)

        it("floors the discount at 0 and plays a no-target spell directly (no target picker)", function()
            -- Barter: echo_cost 1, no target_filter. Discounted: max(0, 1-2) = 0.
            State.players.player1.echo = 1
            State.players.player1.hand = { "Barter" }
            make_unit("u1", "player1", "Footman")
            make_unit("e1", "player2", "Footman")
            setup_activation("u1")

            local prompted_target = false
            State._decision_auto_resolver = function(d)
                if d.type == "action_select_spell_target" then
                    prompted_target = true
                end
                return { card_name = "Barter" }
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.is_false(prompted_target, "Barter has no target_filter -- must not route through the target picker")
            assert.are.equal(1, State.players.player1.echo, "floor(1-2, 0) = 0 -- echo is untouched")
            assert.is_true(State.current_activation._liastrum_used)
        end)

        it("deducts the discounted cost when playing a spell that needs a target", function()
            State.players.player1.echo = 5
            State.players.player1.hand = { "Liastrum Discharge" } -- cost 3, discounted to 1
            make_unit("u1", "player1", "Footman")
            make_unit("e1", "player2", "Footman")
            make_unit("target", "player2", "Footman", { health = 20, max_health = 20 })
            setup_activation("u1")

            State._decision_auto_resolver = function(d)
                if d.type == "action_select_spell_target" then
                    return { target_id = "target" }
                end
                return { card_name = "Liastrum Discharge" }
            end

            Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

            assert.are.equal(4, State.players.player1.echo, "5 - (3 - 2) = 4")
            assert.are.equal(18, State.units["target"].health, "2 base damage landed on the target")
            assert.is_true(State.current_activation._liastrum_used)
            assert.are.same({}, State.players.player1.hand, "the played spell left the hand")
            local discarded = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Liastrum Discharge" then
                    discarded = true
                end
            end
            assert.is_true(discarded)
        end)

        it(
            "cancelling target selection still spends the once-per-activation flag (set before anything can fail)",
            function()
                State.players.player1.echo = 5
                State.players.player1.hand = { "Liastrum Discharge" }
                make_unit("u1", "player1", "Footman")
                make_unit("e1", "player2", "Footman")
                setup_activation("u1")

                State._decision_auto_resolver = function(d)
                    if d.type == "action_select_spell_target" then
                        return "cancel"
                    end
                    return { card_name = "Liastrum Discharge" }
                end

                Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

                assert.are.equal(5, State.players.player1.echo, "cancelling never reaches the echo deduction")
                assert.is_true(
                    State.current_activation._liastrum_used,
                    "choosing a card already spent the privilege, even though targeting was cancelled"
                )
                assert.are.same({ "Liastrum Discharge" }, State.players.player1.hand, "the card was never played")
            end
        )

        it(
            "offers and successfully plays a channel even though the player already played a channel earlier "
                .. "this activation (finding 4, fix round 1)",
            function()
                -- Barter: channel, echo_cost 1, no target_filter -- keeps
                -- this test focused on the channel_played gate alone.
                State.players.player1.echo = 5
                State.players.player1.hand = { "Barter" }
                make_unit("u1", "player1", "Footman")
                make_unit("e1", "player2", "Footman")
                setup_activation("u1")
                -- Simulate the player having already cast a normal channel
                -- earlier in this SAME activation, before the kill.
                State.current_activation.channel_played = true

                local offered = nil
                State._decision_auto_resolver = function(d)
                    offered = d.context.playable
                    return { card_name = "Barter" }
                end

                Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

                assert.are.same(
                    { "Barter" },
                    offered,
                    "a channel already played this activation must still be offered -- the free cast "
                        .. "bypasses the once-per-activation channel limit, it doesn't share it"
                )
                assert.is_true(State.current_activation._liastrum_used)
                assert.are.same(
                    {},
                    State.players.player1.hand,
                    "the spell actually resolved -- it was NOT a silent no-op"
                )
                assert.is_true(
                    State.current_activation.channel_played,
                    "restored to its pre-free-cast value (true) afterwards -- the NEXT normal channel "
                        .. "this activation is still correctly blocked"
                )
            end
        )

        it(
            "a render failure on the target picker (action_select_spell_target) does not strand done() "
                .. "(finding 1, fix round 1)",
            function()
                make_unit("killer", "player1", "Footman")
                make_unit("victim", "player2", "Footman", { health = 5 })
                make_unit("target", "player2", "Footman", { health = 20, max_health = 20 })
                State.players.player1.echo = 5
                State.players.player1.hand = { "Liastrum Discharge" }
                setup_activation("killer")

                -- The first decision (liastrum_transmuter) renders fine; the
                -- SECOND (the spell target picker raised inside its
                -- callback) is the one that blows up -- e.g. the documented
                -- CLR/NRE class on unit target buttons.
                State._on_pending_decision = function(d)
                    if d.type == "action_select_spell_target" then
                        error("UI hook blew up rendering the action_select_spell_target prompt")
                    end
                end

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", "killer", function()
                    completed = completed + 1
                end)

                assert.are.equal("liastrum_transmuter", State.pending_decision and State.pending_decision.type)
                State.resolve_decision({ card_name = "Liastrum Discharge" })

                assert.are.equal(1, completed, "on_complete must fire exactly once despite the refused target picker")
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
                assert.are.equal(
                    5,
                    State.players.player1.echo,
                    "play_it never ran -- the discounted echo was never deducted"
                )
                assert.are.same(
                    { "Liastrum Discharge" },
                    State.players.player1.hand,
                    "the card was never played -- a refused pick must not silently spend it"
                )
                assert.are.equal(20, State.units.target.health, "no damage landed -- the spell never resolved")

                State._on_pending_decision = nil
            end
        )

        it(
            "does not let the opponent's counter-spell cost 0 while the free-cast flag is live "
                .. "(finding 2, fix round 1)",
            function()
                -- Neutralizing Ward: swift counter-spell, cost 3, only
                -- counters channels -- Liastrum Discharge (played free
                -- below) is a channel, so this is a real, live counter
                -- opportunity.
                State.players.player1.echo = 5
                State.players.player1.hand = { "Liastrum Discharge" } -- channel, cost 3, discounted to 1
                State.players.player2.echo = 10
                State.players.player2.hand = { "Neutralizing Ward" }
                make_unit("u1", "player1", "Footman")
                make_unit("e1", "player2", "Footman")
                make_unit("target", "player2", "Footman", { health = 20, max_health = 20 })
                setup_activation("u1")

                local captured_cost = nil
                State._decision_auto_resolver = function(d)
                    if d.type == "action_select_spell_target" then
                        return { target_id = "target" }
                    elseif d.type == "swift_reaction" then
                        -- Read the price the responder is ACTUALLY being
                        -- offered -- the exploit under test is that this
                        -- reads 0 while player1's own free-cast flag is
                        -- live, instead of Neutralizing Ward's real cost.
                        captured_cost = Spells.get_echo_cost("player2", "Neutralizing Ward")
                        return nil -- decline; only observing the price offered
                    end
                    return { card_name = "Liastrum Discharge" }
                end

                Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

                assert.are.equal(
                    3,
                    captured_cost,
                    "the opponent's own counter-swift must be priced at its real cost, "
                        .. "not the caster's free-cast discount"
                )
            end
        )

        it(
            "mirrors a successful free cast to the physical hand zone via Bridge.discard_hand_card_by_name "
                .. "(finding 3, fix round 1)",
            function()
                local saved_bridge = _G.Bridge
                local discard_spy = spy.new(function()
                    return true
                end)
                _G.Bridge = { discard_hand_card_by_name = discard_spy }

                State.players.player1.echo = 1
                State.players.player1.hand = { "Barter" } -- no target_filter, discounted to 0
                make_unit("u1", "player1", "Footman")
                make_unit("e1", "player2", "Footman")
                setup_activation("u1")

                State._decision_auto_resolver = function()
                    return { card_name = "Barter" }
                end

                Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

                assert.spy(discard_spy).was.called(1)
                assert.spy(discard_spy).was.called_with("player1", "Barter")

                _G.Bridge = saved_bridge
            end
        )

        it(
            "does not call Bridge.discard_hand_card_by_name when the player declines (finding 3, fix round 1)",
            function()
                local saved_bridge = _G.Bridge
                local discard_spy = spy.new(function()
                    return true
                end)
                _G.Bridge = { discard_hand_card_by_name = discard_spy }

                State.players.player1.echo = 5
                State.players.player1.hand = { "Liastrum Discharge" }
                make_unit("u1", "player1", "Footman")
                make_unit("e1", "player2", "Footman")
                setup_activation("u1")

                State._decision_auto_resolver = function()
                    return nil -- decline
                end

                Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })

                assert.spy(discard_spy).was_not.called()

                _G.Bridge = saved_bridge
            end
        )

        -- =====================================================
        -- Task 6 review finding 4 (2026-08-05): the whole-branch review's
        -- own findings 1/2/7 fixes (guarded_bridge_call at both physical
        -- mirrors + find_playable's protected restore) shipped with NO
        -- spec that actually exercises the fault path -- reverting any of
        -- them left the suite fully green. This spec makes the stubbed
        -- Bridge function THROW and asserts the terminal (done(), observed
        -- via process_defeat's on_complete) still runs exactly once --
        -- reverting the guarded_bridge_call wrap around
        -- Bridge.discard_hand_card_by_name in play_it's on_done (back to a
        -- bare call) makes this fail: the throw happens INSIDE
        -- decision.callback, which State.resolve_decision already
        -- pcall-wraps (so the throw itself never escapes to this test) --
        -- but done_once() sits AFTER the bare call in source order, so it
        -- is skipped, and the continuation drain's on_complete (this test's
        -- `completed` counter) never fires.
        -- =====================================================

        it(
            "a fault in Bridge.discard_hand_card_by_name does not strand done() -- the on_unit_defeated "
                .. "drain still completes exactly once despite the physical mirror throwing "
                .. "(finding 1/finding 4, 2026-08-05 whole-branch review guarded_bridge_call)",
            function()
                local saved_bridge = _G.Bridge
                _G.Bridge = {
                    discard_hand_card_by_name = function()
                        error("mock NRE -- stale card wrapper")
                    end,
                }

                make_unit("killer", "player1", "Footman")
                make_unit("victim", "player2", "Footman", { health = 5 })
                State.players.player1.echo = 1
                State.players.player1.hand = { "Barter" } -- no target_filter, discounted to 0
                setup_activation("killer")

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", "killer", function()
                    completed = completed + 1
                end)

                assert.are.equal("liastrum_transmuter", State.pending_decision and State.pending_decision.type)
                State.resolve_decision({ card_name = "Barter" })

                _G.Bridge = saved_bridge

                assert.are.equal(1, completed, "done() still fired exactly once despite the mirror throwing")
                assert.is_nil(State.pending_decision, "no residue: pending_decision")
                assert.are.equal(0, #State._decision_queue, "no residue: decision queue")
                assert.is_false(State._draining_decision_queue, "no residue: drain latch")
                assert.are.equal(
                    1,
                    State.players.player1.echo,
                    "the free cast itself still resolved -- floor(1-2, 0) = 0, echo untouched -- only the "
                        .. "physical mirror faulted"
                )
                assert.are.same(
                    {},
                    State.players.player1.hand,
                    "the card still left the hand -- the spell "
                        .. "resolved logically despite the physical mirror faulting"
                )
            end
        )

        -- ---------------------------------------------------------------
        -- G2 continuation shape: routed through the REAL async pipeline
        -- (Combat.apply_damage + Combat.process_defeat with an on_complete),
        -- exercising the on_unit_defeated continuations channel and the
        -- on_refused / revalidate contracts (G1) -- mirrors Call the
        -- Fallen's own G2 block above.
        -- ---------------------------------------------------------------

        it("pushes run(done) onto data.continuations instead of raising bare, when the caller supports it", function()
            make_unit("killer", "player1", "Footman")
            make_unit("victim", "player2", "Footman", { health = 5 })
            State.players.player1.echo = 5
            State.players.player1.hand = { "Barter" }
            setup_activation("killer")

            local captured_count = nil
            Events.on("on_unit_defeated", function(data)
                if data.continuations then
                    captured_count = #data.continuations
                end
            end, { source_id = "test:liastrum_continuations_probe", priority = 4 })

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                killer_owner = "player1",
                card_name = "Footman",
                continuations = {},
            })

            assert.are.equal(1, captured_count)
        end)

        it("revalidate drops a stale entry when nothing is playable any more, without stranding done()", function()
            make_unit("killer", "player1", "Footman")
            make_unit("victim", "player2", "Footman", { health = 5 })
            State.players.player1.echo = 5
            State.players.player1.hand = { "Barter" }
            setup_activation("killer")

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", "killer", function()
                completed = completed + 1
            end)

            local entry = State.pending_decision
            assert.is_not_nil(entry)
            assert.are.equal("liastrum_transmuter", entry.type)

            -- The hand empties before this entry is promoted.
            State.players.player1.hand = {}
            local ok = entry.revalidate(entry)
            assert.is_false(ok)
            assert.are.equal(1, completed, "the continuation still advanced exactly once")

            -- A second revalidate / on_refused / callback must not re-advance
            -- (one-shot guard, same shape as the sibling G2 tasks).
            entry.on_refused()
            entry.callback(nil)
            assert.are.equal(1, completed)
        end)

        it(
            "revalidate drops a stale entry when current_activation has changed identity, without stranding done()",
            function()
                make_unit("killer", "player1", "Footman")
                make_unit("victim", "player2", "Footman", { health = 5 })
                make_unit("other", "player2", "Footman")
                State.players.player1.echo = 5
                State.players.player1.hand = { "Barter" }
                setup_activation("killer")

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", "killer", function()
                    completed = completed + 1
                end)

                local entry = State.pending_decision
                assert.is_not_nil(entry)

                -- The activation this trigger was scoped to has ended and a
                -- different one has started before this entry was promoted.
                setup_activation("other")
                local ok = entry.revalidate(entry)
                assert.is_false(ok)
                assert.are.equal(1, completed)
            end
        )

        it("refusal (on_refused) calls done() exactly once and the defeat still completes, with no mutation", function()
            make_unit("killer", "player1", "Footman")
            make_unit("victim", "player2", "Footman", { health = 5 })
            State.players.player1.echo = 5
            State.players.player1.hand = { "Barter" }
            setup_activation("killer")

            -- Simulate a UI hook that fails to render this decision.
            State._on_pending_decision = function(d)
                if d.type == "liastrum_transmuter" then
                    error("UI hook blew up rendering the liastrum_transmuter prompt")
                end
            end

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", "killer", function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
            assert.are.equal(5, State.players.player1.echo, "on_refused made no mutation")
            assert.are.same({ "Barter" }, State.players.player1.hand)
            assert.is_falsy(State.current_activation and State.current_activation._liastrum_used)

            State._on_pending_decision = nil
        end)

        -- Superseded by finding 4 (fix round 1): find_playable now validates
        -- every candidate against Spells.can_play_spell BEFORE offering it,
        -- so a channel that can_play_spell would reject for "not your
        -- unit's activation" is never offered at all any more -- the
        -- silent-offer-then-refund shape this test used to pin can no
        -- longer be reached through the normal offer path. Replaced by the
        -- two specs below, which pin the NEW, correct behavior: the channel
        -- is excluded up front (first test), while a swift -- which
        -- can_play_spell does not activation-scope -- is unaffected by the
        -- same cross-activation setup (second test). The refund-on-failure
        -- branch in play_it's on_done callback is left in place as
        -- defense-in-depth per G1 ("done() fires ... on every path
        -- including a failed play_spell") even though it is not known to be
        -- reachable through the offer path any more.
        it(
            "does not offer a channel when it's not the offering player's own unit's activation "
                .. "(cross-activation retaliation kill), and the drain still completes cleanly "
                .. "(finding 4, fix round 1)",
            function()
                make_unit("killer", "player1", "Footman")
                make_unit("mover", "player2", "Footman")
                make_unit("victim", "player2", "Footman", { health = 5 })
                State.players.player1.echo = 5
                State.players.player1.hand = { "Liastrum Discharge" } -- channel
                setup_activation("mover")

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", "killer", function()
                    completed = completed + 1
                end)

                assert.is_nil(
                    State.pending_decision,
                    "a channel that can't legally be free-cast right now must never be offered at all"
                )
                assert.are.equal(1, completed, "the drain still completes even though nothing was offered")
                assert.are.equal(5, State.players.player1.echo)
                assert.are.same({ "Liastrum Discharge" }, State.players.player1.hand)
            end
        )

        it(
            "does not offer a channel when it's not the offering player's own unit's activation, even when "
                .. "the FULL cost exceeds echo but the discounted cost is affordable "
                .. "(finding 1, fix round 2)",
            function()
                -- Liastrum Discharge: channel, echo_cost 3, discounted to 1.
                -- echo = 2 sits in the band [discounted_cost, full_cost) =
                -- [1, 3) -- exactly the band the fix round 1 spec above
                -- never exercised (it used echo = 5, where the FULL cost is
                -- already affordable, so can_play_spell's own cost check at
                -- spells.lua:644-647 never short-circuits before the
                -- channel-specific "not your unit's activation" gate at
                -- :664-667 gets a chance to run). At echo = 2, the OLD
                -- find_playable treated can_play_spell's "insufficient
                -- echo" reason as an unconditional pass-through escape
                -- hatch, so the channel-specific gate was never evaluated
                -- at all and the card was wrongly offered.
                make_unit("killer", "player1", "Footman")
                make_unit("mover", "player2", "Footman")
                make_unit("victim", "player2", "Footman", { health = 5 })
                State.players.player1.echo = 2
                State.players.player1.hand = { "Liastrum Discharge" } -- channel
                setup_activation("mover")

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", "killer", function()
                    completed = completed + 1
                end)

                assert.is_nil(
                    State.pending_decision,
                    "a channel that can't legally be free-cast right now must never be offered at all, "
                        .. "even when only the DISCOUNTED cost is affordable"
                )
                assert.are.equal(1, completed, "the drain still completes even though nothing was offered")
                assert.are.equal(2, State.players.player1.echo, "no echo was ever deducted or refunded")
                assert.are.same({ "Liastrum Discharge" }, State.players.player1.hand)
            end
        )

        it(
            "still offers (and can still play) a swift across the same activation boundary that blocks a "
                .. "channel -- can_play_spell does not activation-scope swifts (finding 4, fix round 1)",
            function()
                make_unit("killer", "player1", "Footman")
                make_unit("mover", "player2", "Footman")
                make_unit("victim", "player2", "Footman", { health = 5 })
                State.players.player1.echo = 5
                State.players.player1.hand = { "Death Undone" } -- swift, echo_cost 2, discounted to 0
                setup_activation("mover")

                local offered = nil
                State._decision_auto_resolver = function(d)
                    offered = d.context.playable
                    return { card_name = "Death Undone" }
                end

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", "killer", function()
                    completed = completed + 1
                end)

                assert.are.same({ "Death Undone" }, offered)
                assert.are.equal(1, completed)
                assert.are.same({}, State.players.player1.hand, "the swift actually resolved -- not a silent no-op")
            end
        )

        -- =====================================================
        -- Task 6 review finding 4 (2026-08-05): find_playable's protected
        -- restore (finding 7 of the whole-branch review) had no spec that
        -- exercised the fault. find_playable temporarily bumps
        -- player.echo and clears activation_ref.channel_played BEFORE
        -- calling Spells.can_play_spell for each candidate card, restoring
        -- both after the scan. Reverting the wrapping pcall (restoring
        -- unconditionally OUTSIDE it) back to bare, unprotected restore
        -- statements immediately after the can_play_spell call makes this
        -- fail: a throw inside can_play_spell skips straight past those
        -- restore lines, permanently leaking the inflated echo and the
        -- cleared channel_played flag.
        -- =====================================================

        it(
            "find_playable's temporary echo/channel_played manipulation is rolled back even when "
                .. "Spells.can_play_spell throws mid-scan (finding 7, 2026-08-05 whole-branch review)",
            function()
                local saved_can_play_spell = Spells.can_play_spell
                Spells.can_play_spell = function()
                    error("mock NRE inside can_play_spell")
                end

                make_unit("killer", "player1", "Footman")
                make_unit("victim", "player2", "Footman", { health = 5 })
                -- Finding (2026-08-05 Task 6 review, item 2): echo must sit in the
                -- discount band [discounted_cost, full_cost) = [1, 3), NOT at/above
                -- the full cost. At echo = 5, the temp bump is
                -- math.max(real_echo, echo_cost) = math.max(5, 3) = 5 -- identical
                -- to the real value, so the post-restore assertion passes whether
                -- or not the restore actually ran. At echo = 2, the bump is
                -- math.max(2, 3) = 3, genuinely different from the real value, so
                -- a reverted (unprotected) restore would leak 3 and the assertion
                -- below would catch it.
                State.players.player1.echo = 2
                State.players.player1.hand = { "Liastrum Discharge" } -- channel, echo_cost 3
                setup_activation("killer")
                -- A non-default value (setup_activation's own default is
                -- false) so a restore-to-false-by-accident cannot pass this
                -- assertion by coincidence.
                State.current_activation.channel_played = true

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", "killer", function()
                    completed = completed + 1
                end)

                Spells.can_play_spell = saved_can_play_spell

                assert.are.equal(
                    1,
                    completed,
                    "the on_unit_defeated drain still completes (advance-on-failure) even though the scan faulted"
                )
                assert.is_nil(State.pending_decision, "the scan never got as far as raising a prompt")
                assert.are.equal(
                    2,
                    State.players.player1.echo,
                    "the temporary echo bump (to cover can_play_spell's own cost check, inflated to 3 here) "
                        .. "must be rolled back to the real 2 even when the scan faults mid-loop"
                )
                assert.is_true(
                    State.current_activation.channel_played,
                    "the temporary channel_played clear must be rolled back even when the scan faults mid-loop"
                )
            end
        )
    end)

    -- =========================================================
    -- 7. Death's Whisper (C1, Phase C reactive-prompt rewrite)
    -- =========================================================

    describe("Death's Whisper", function()
        local saved_bridge
        local move_bottom_spy

        before_each(function()
            Legacies.register("player1", "Death's Whisper")

            -- This file never requires "bridge" (see legacies_spec.lua's
            -- require list at the top), so without this stub
            -- Movement.is_within's `if Bridge and Bridge.within_rim then`
            -- branch (movement.lua:233) is always false and it silently
            -- falls through to the pre-G6 center-to-center formula --
            -- which the 3"/10" distance specs below can't tell apart from
            -- the real rim-to-rim path (both metrics agree at those
            -- distances). Installing a minimal rim-to-rim stub, scoped to
            -- just this describe block, lets one test actually distinguish
            -- them (see "peeks top card when bearer is out of range
            -- center-to-center but within range rim-to-rim" below) without
            -- risking the dozens of OTHER Movement.is_within/is_nearby call
            -- sites across the engine (combat.lua, effects.skills,
            -- effects.spells_swift, effects.stat_mods, effects.templates,
            -- phases.lua) that this same spec file's other describe blocks
            -- exercise via require("combat") etc. -- a file-wide
            -- require("bridge") would silently flip THEIR distance math too.
            -- Fixed 0.75" radius matches bridge.lua's
            -- FALLBACK_BASE_RADIUS_INCHES (the value Bridge.get_base_radius
            -- falls back to for a GUID with no resolvable standee, which is
            -- exactly this spec file's situation -- make_unit's guid is a
            -- plain string, not a real spawned object).
            saved_bridge = _G.Bridge
            -- Returns true (mirror performed) by default -- finding 6
            -- (2026-08-05 whole-branch review) gates the LOGICAL reorder on
            -- this return value, so a spy that returned nothing (the old
            -- shape) would make every "bottom" test below silently stop
            -- reordering the logical deck. The dedicated "mirror reports it
            -- could not run" test further down overrides this to return
            -- false to pin the opposite branch.
            move_bottom_spy = spy.new(function()
                return true
            end)
            _G.Bridge = {
                get_base_radius = function()
                    return 0.75
                end,
                within_rim = function(uid_a, uid_b, range_inches)
                    local ua = State.units[uid_a]
                    local ub = State.units[uid_b]
                    if not ua or not ub then
                        return false
                    end
                    local center = Movement.to_inches(Movement.distance(ua.position, ub.position))
                    local rim = math.max(0, center - 0.75 - 0.75)
                    return rim <= range_inches + 0.001
                end,
                -- Spy for finding 1 (fix round 1): proves the "bottom"
                -- choice also mirrors the deck reorder physically, not just
                -- in State.players[pk].deck.
                move_deck_top_to_bottom = move_bottom_spy,
            }
        end)

        after_each(function()
            _G.Bridge = saved_bridge
        end)

        it("peeks top card when unit within 6 inches (rim-to-rim) is defeated", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")

            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 0,
            })
            State.players.player1.deck = { "TopCard", "SecondCard" }

            local peeked = nil
            State._decision_auto_resolver = function(d)
                peeked = d.context.card
                return { place = "top" } -- leave on top
            end

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 3, y = 0, z = 0 },
            })

            assert.are.equal("TopCard", peeked)
        end)

        it("bottom choice reorders the deck", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")

            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 0,
            })
            State.players.player1.deck = { "TopCard", "SecondCard" }

            State._decision_auto_resolver = function()
                return { place = "bottom" }
            end

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 3, y = 0, z = 0 },
            })

            assert.are.equal("SecondCard", State.players.player1.deck[1])
            assert.are.equal("TopCard", State.players.player1.deck[2])
            -- Finding 1 (fix round 1): the logical reorder above must be
            -- paired with its physical mirror -- otherwise the table's
            -- deck order never changes and permanently desyncs from
            -- State.players.player1.deck (see Bridge.move_deck_top_to_bottom's
            -- doc block).
            assert.spy(move_bottom_spy).was.called(1)
            assert.spy(move_bottom_spy).was.called_with("player1")
        end)

        it(
            "bottom choice leaves BOTH the logical and physical deck order untouched when the physical "
                .. "mirror reports it could not run (finding 6, 2026-08-05 whole-branch review: pairing, "
                .. "not honouring the choice at the cost of a permanent desync, e.g. a real 2-card deck "
                .. "where Bridge.move_deck_top_to_bottom's <3-cards guard no-ops)",
            function()
                move_bottom_spy = spy.new(function()
                    return false
                end)
                _G.Bridge.move_deck_top_to_bottom = move_bottom_spy

                make_unit("bearer", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    skills = { { name = "Death's Whisper", level = 1 } },
                })
                EffectRegistry.register_unit_skills("bearer")

                make_unit("victim", "player2", "TestUnit", {
                    position = { x = 3, y = 0, z = 0 },
                    health = 0,
                })
                State.players.player1.deck = { "TopCard", "SecondCard" }

                State._decision_auto_resolver = function()
                    return { place = "bottom" }
                end

                Events.fire("on_unit_defeated", {
                    unit_id = "victim",
                    owner = "player2",
                    card_name = "TestUnit",
                    position = { x = 3, y = 0, z = 0 },
                })

                assert.spy(move_bottom_spy).was.called(1)
                assert.are.equal(
                    "TopCard",
                    State.players.player1.deck[1],
                    "logical deck stays put -- a no-op mirror must not be paired with a logical-only reorder"
                )
                assert.are.equal("SecondCard", State.players.player1.deck[2])
            end
        )

        -- =====================================================
        -- Task 6 review finding 6 ("Final fixes 2", 2026-08-05):
        -- Bridge.move_deck_top_to_bottom returns false on FIVE distinct
        -- no-op/fault paths (bridge.lua), but the "not mirrored" chat
        -- beacon used to hardcode "deck is too small to physically move a
        -- card to the bottom" for every single one of them. It must report
        -- the SECOND return value (the actual reason) instead.
        -- =====================================================

        it(
            "the 'not mirrored' beacon reports the ACTUAL reason from Bridge.move_deck_top_to_bottom's "
                .. "second return value, not a hardcoded 'deck is too small' message",
            function()
                move_bottom_spy = spy.new(function()
                    return false, "deck has collapsed to a single card -- top and bottom are already the same card"
                end)
                _G.Bridge.move_deck_top_to_bottom = move_bottom_spy

                make_unit("bearer", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    skills = { { name = "Death's Whisper", level = 1 } },
                })
                EffectRegistry.register_unit_skills("bearer")

                make_unit("victim", "player2", "TestUnit", {
                    position = { x = 3, y = 0, z = 0 },
                    health = 0,
                })
                State.players.player1.deck = { "TopCard", "SecondCard" }

                State._decision_auto_resolver = function()
                    return { place = "bottom" }
                end

                local saved_print = _G.printToAll
                local messages = {}
                _G.printToAll = function(msg)
                    table.insert(messages, msg)
                end

                Events.fire("on_unit_defeated", {
                    unit_id = "victim",
                    owner = "player2",
                    card_name = "TestUnit",
                    position = { x = 3, y = 0, z = 0 },
                })

                _G.printToAll = saved_print

                local found_actual_reason = false
                local found_hardcoded_lie = false
                for _, msg in ipairs(messages) do
                    if type(msg) == "string" and msg:find("collapsed to a single card", 1, true) then
                        found_actual_reason = true
                    end
                    if
                        type(msg) == "string"
                        and msg:find("too small to physically move", 1, true)
                        and not msg:find("collapsed", 1, true)
                    then
                        found_hardcoded_lie = true
                    end
                end
                assert.is_true(
                    found_actual_reason,
                    "the beacon must include the actual reason bridge.lua reported, not a generic message"
                )
                assert.is_false(
                    found_hardcoded_lie,
                    "the beacon must not claim 'too small' when the real cause was a different no-op path"
                )
            end
        )

        it("top choice (or any non-bottom choice) leaves the deck order unchanged", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")

            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 0,
            })
            State.players.player1.deck = { "TopCard", "SecondCard" }

            State._decision_auto_resolver = function()
                return { place = "top" }
            end

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 3, y = 0, z = 0 },
            })

            assert.are.equal("TopCard", State.players.player1.deck[1])
            assert.are.equal("SecondCard", State.players.player1.deck[2])
            -- "Top" is not "bottom" -- the physical deck must not be touched.
            assert.spy(move_bottom_spy).was_not.called()
        end)

        it("does not trigger if bearer is too far away (rim-to-rim, > 6 inches)", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")

            make_unit("victim", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
                health = 0,
            })
            State.players.player1.deck = { "TopCard" }

            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 10, y = 0, z = 0 },
            })

            assert.is_false(decision_fired)
        end)

        it("peeks top card when out of range center-to-center but within range rim-to-rim (pins G6)", function()
            -- Center-to-center distance is 7.2" -- OUT of range under the
            -- pre-G6 `Movement.distance(...) <= Movement.to_tts(6)` check
            -- this handler used to run. Rim-to-rim subtracts both units'
            -- 0.75" base radii (1.5" total, per this describe block's
            -- Bridge stub), landing at 5.7" -- IN range. This is the only
            -- distance band where the two metrics disagree (rim distance is
            -- always <= center distance for non-negative radii, so
            -- "center says in range, rim says out" can never happen) --
            -- the 3"/10" specs elsewhere in this block can't tell rim-to-rim
            -- apart from center-to-center; only this one can. Reverting the
            -- engine's `Movement.is_within(uid, data.unit_id, 6)` call back
            -- to raw `Movement.distance` flips this assertion to false.
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")

            make_unit("victim", "player2", "TestUnit", {
                position = { x = 7.2, y = 0, z = 0 },
                health = 0,
            })
            State.players.player1.deck = { "TopCard" }

            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return { place = "top" }
            end

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 7.2, y = 0, z = 0 },
            })

            assert.is_true(decision_fired)
        end)

        it("does not trigger when the owner's deck is empty (and does not fire on_cards_peeked)", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")

            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 0,
            })
            State.players.player1.deck = {}

            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            local peek_fired = false
            Events.on("on_cards_peeked", function(data)
                if data.source == "deaths_whisper" then
                    peek_fired = true
                end
            end)

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 3, y = 0, z = 0 },
            })

            assert.is_false(decision_fired)
            assert.is_false(peek_fired)
        end)

        -- S215 fix round (review A4): once per BEARER now ("this unit": each bearer with the enemy in range looks)
        it("fires once per bearer when two bearers are in range", function()
            make_unit("bearer1", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer1")
            make_unit("bearer2", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer2")

            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 0,
            })
            State.players.player1.deck = { "TopCard" }

            local fire_count = 0
            State._decision_auto_resolver = function()
                fire_count = fire_count + 1
                return { place = "top" }
            end

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 3, y = 0, z = 0 },
            })

            assert.are.equal(2, fire_count)
        end)

        it("falls back to data.position when the defeated unit is already gone from State.units", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")
            -- Deliberately no make_unit("already_gone", ...): this models a
            -- caller where the defeated unit has already left State.units by
            -- the time the handler runs (combat.lua's real on_unit_defeated
            -- fire always still has the unit present -- see the two-unit-id
            -- primary path above -- but the fallback exists for callers that
            -- don't guarantee that, per the plan).
            State.players.player1.deck = { "TopCard" }

            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return { place = "top" }
            end

            Events.fire("on_unit_defeated", {
                unit_id = "already_gone",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 3, y = 0, z = 0 },
            })

            assert.is_true(decision_fired)
        end)

        it("positional fallback still respects the 6-inch range", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")
            State.players.player1.deck = { "TopCard" }

            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end

            Events.fire("on_unit_defeated", {
                unit_id = "already_gone",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 10, y = 0, z = 0 },
            })

            assert.is_false(decision_fired)
        end)

        -- Characterization guard for the A7 collapse of this site onto
        -- Movement.is_within_position. The positional fallback is ONE-SIDED
        -- rim: only the bearer has a standee to read a radius from, so its
        -- radius alone comes off the centre-to-centre distance (G6). 6.5"
        -- centre minus a 0.75" base is 5.75" — inside 6". A collapse that
        -- reverted the site to plain centre-to-centre reads 6.5" and rejects
        -- it, silently shortening a legal range by a base radius.
        it("positional fallback measures rim-to-rim, not centre-to-centre", function()
            _G.Bridge = {
                get_base_radius = function()
                    return 0.75
                end,
            }
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")
            State.players.player1.deck = { "TopCard" }

            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end

            Events.fire("on_unit_defeated", {
                unit_id = "already_gone",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 6.5, y = 0, z = 0 },
            })

            assert.is_true(decision_fired, "6.5in centre minus the bearer's 0.75in base is 5.75in -- inside 6in")
        end)

        -- ---------------------------------------------------------------
        -- G2 continuation shape: routed through the REAL async pipeline
        -- (Combat.apply_damage + Combat.process_defeat with an on_complete),
        -- not a bare Events.fire -- these exercise the on_unit_defeated
        -- continuations channel and the on_refused / revalidate contracts
        -- (G1) that only exist on that path.
        -- ---------------------------------------------------------------

        it("pushes run(done) onto data.continuations instead of raising bare, when the caller supports it", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")
            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 0,
            })
            State.players.player1.deck = { "TopCard" }

            -- Priority 4 ("cleanup") runs AFTER Death's Whisper's own
            -- priority-3 handler within the SAME synchronous Events.fire
            -- call (events.lua:74-89) -- i.e. before combat.lua's _drain
            -- even starts -- so this captures exactly what Death's Whisper
            -- appended, distinguishing "queued a continuation" (G2 shape)
            -- from "raised bare and mutated state directly inline" (the
            -- pre-Phase-C shape, which never touches data.continuations at
            -- all).
            local captured_count = nil
            Events.on("on_unit_defeated", function(data)
                if data.continuations then
                    captured_count = #data.continuations
                end
            end, { source_id = "test:deaths_whisper_continuations_probe", priority = 4 })

            Events.fire("on_unit_defeated", {
                unit_id = "victim",
                owner = "player2",
                card_name = "TestUnit",
                position = { x = 3, y = 0, z = 0 },
                continuations = {},
            })

            assert.are.equal(1, captured_count)
        end)

        it("refusal (on_refused) calls done() exactly once and the defeat still completes", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")
            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 5,
            })
            State.players.player1.deck = { "TopCard", "SecondCard" }

            -- Same continuations probe as above -- proves the completion
            -- below is reached BECAUSE on_refused advanced a real
            -- continuation, not because the old bare handler never blocked
            -- the drain in the first place.
            local captured_count = nil
            Events.on("on_unit_defeated", function(data)
                if data.continuations then
                    captured_count = #data.continuations
                end
            end, { source_id = "test:deaths_whisper_continuations_probe", priority = 4 })

            -- Simulate a UI hook that fails to render this specific decision
            -- (mirrors templates_spec.lua's Persist/Protection/Distract
            -- "render failure" specs) -- State._on_pending_decision is not
            -- wired at all outside main.lua, so this is the only way to
            -- exercise the on_refused contract at the engine level.
            State._on_pending_decision = function(d)
                if d.type == "deaths_whisper" then
                    error("UI hook blew up rendering the deaths_whisper prompt")
                end
            end

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", nil, function()
                completed = completed + 1
            end)

            assert.are.equal(1, captured_count, "Death's Whisper queued a continuation (G2 shape)")
            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
            -- on_refused only calls done(); it must not apply the "bottom"
            -- mutation (the callback that does that never ran) -- same as
            -- answering "keep on top".
            assert.are.equal("TopCard", State.players.player1.deck[1])
            assert.are.equal("SecondCard", State.players.player1.deck[2])
            assert.is_nil(State.units["victim"], "the defeat still finalized (unit removed)")
            assert.spy(move_bottom_spy).was_not.called()

            State._on_pending_decision = nil
        end)

        it(
            "a fault IN the physical mirror itself does not strand done(), and (finding 6, 2026-08-05 "
                .. "whole-branch review) leaves the logical deck untouched too -- a THROWING mirror is "
                .. "no more trustworthy than a guarded no-op, so pairing treats it the same way",
            function()
                make_unit("bearer", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    skills = { { name = "Death's Whisper", level = 1 } },
                })
                EffectRegistry.register_unit_skills("bearer")
                make_unit("victim", "player2", "TestUnit", {
                    position = { x = 3, y = 0, z = 0 },
                    health = 5,
                })
                State.players.player1.deck = { "TopCard", "SecondCard" }

                -- The real Bridge.move_deck_top_to_bottom can fault with a CLR
                -- NullReferenceException on a stale deck wrapper
                -- (Bridge._resolve_deck -> _try_zone_scan's `obj.type` read,
                -- hardened in re-ruling wave R2 to return nil instead of
                -- faulting, but still not something a spec can fake for a
                -- genuine pcall-bypassing CLR fault). A plain Lua error
                -- exercises the same property this spec pins: a fault IN
                -- the mirror itself must never strand done(). Re-ruling
                -- wave R1 runs the mirror SYNCHRONOUSLY, wrapped in pcall,
                -- with done_once() called unconditionally right after --
                -- see the callback's own comment for the full ordering
                -- history (round 1 -> round 2 -> consolidated wave ->
                -- re-ruling).
                move_bottom_spy = spy.new(function()
                    error("simulated fault resolving the destroyed/respawned deck")
                end)
                _G.Bridge.move_deck_top_to_bottom = move_bottom_spy

                State._decision_auto_resolver = function()
                    return { place = "bottom" }
                end

                local completed = 0
                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", nil, function()
                    completed = completed + 1
                end)

                assert.spy(move_bottom_spy).was.called(1)
                assert.are.equal(
                    1,
                    completed,
                    "on_complete must fire exactly once even though the physical mirror faulted"
                )
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
                assert.is_nil(State.units["victim"], "the defeat still finalized despite the mirror's fault")
                -- Finding 6 (2026-08-05 whole-branch review): a throw means
                -- we can't confirm the physical mirror actually ran, so the
                -- logical reorder is paired accordingly and skipped too --
                -- the same "no-op mirror -> no logical reorder either" rule
                -- as the dedicated 2-card-deck spec above, just reached via
                -- a fault instead of a guard.
                assert.are.equal("TopCard", State.players.player1.deck[1])
                assert.are.equal("SecondCard", State.players.player1.deck[2])
            end
        )

        it(
            "does NOT schedule the physical mirror via Wait.frames/Wait.time -- it calls "
                .. "Bridge.move_deck_top_to_bottom directly, synchronously, before done() (re-ruling "
                .. "wave R1, reverting the prior 'schedule via Wait.frames before done()' ruling). "
                .. "spec/tts_mock.lua's Wait.frames/Wait.time both run their argument immediately, so "
                .. "this is the only way this describe block can tell the two implementations apart "
                .. "-- both produce IDENTICAL observable ordering under the synchronous mock, per this "
                .. "task's own note (only structural pins, e.g. 'was this API even called', survive "
                .. "that limitation)",
            function()
                make_unit("bearer", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    skills = { { name = "Death's Whisper", level = 1 } },
                })
                EffectRegistry.register_unit_skills("bearer")
                make_unit("victim", "player2", "TestUnit", {
                    position = { x = 3, y = 0, z = 0 },
                    health = 5,
                })
                State.players.player1.deck = { "TopCard", "SecondCard" }

                local wait_frames_spy = spy.on(_G.Wait, "frames")
                local wait_time_spy = spy.on(_G.Wait, "time")

                State._decision_auto_resolver = function()
                    return { place = "bottom" }
                end

                Combat.apply_damage("victim", 99, { source = "test" })
                Combat.process_defeat("victim", nil, function() end)

                assert.spy(move_bottom_spy).was.called(1)
                assert.spy(wait_frames_spy).was_not.called()
                assert.spy(wait_time_spy).was_not.called()
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)

                wait_frames_spy:revert()
                wait_time_spy:revert()
            end
        )

        it("revalidate drops a stale entry when the deck empties before promotion, without stranding done()", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")
            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 5,
            })
            State.players.player1.deck = { "OnlyCard" }

            -- Mirrors a listener like Ark's Vision reacting to the
            -- on_cards_peeked fire (which happens inside run(), BEFORE
            -- enqueue_decision) by draining the deck to empty -- exactly the
            -- "deck changes between enqueue and promotion" race the plan's
            -- revalidate step exists to catch.
            Events.on("on_cards_peeked", function(data)
                if data.source == "deaths_whisper" then
                    State.players.player1.deck = {}
                end
            end)

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", nil, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "the continuation still advanced exactly once")
            assert.is_nil(State.pending_decision, "the stale entry was never shown")
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
            assert.is_nil(State.units["victim"], "the defeat still finalized (unit removed)")
        end)

        it("guards done() with a one-shot flag against a repeat call (finding 2)", function()
            -- rescue_on_clobber is unset on this entry today, so in LIVE
            -- play state.lua never actually calls entry.revalidate a
            -- second time (see the comment on Legacies.
            -- _register_deaths_whisper's done_once local for the exact
            -- rescue-path / re-promotion sequence that WOULD call it twice
            -- if a future author set rescue_on_clobber = true). This test
            -- proves the guard holds regardless -- it drives the entry's
            -- own revalidate/on_refused/callback functions directly,
            -- exactly as those two state.lua call sites would.
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                skills = { { name = "Death's Whisper", level = 1 } },
            })
            EffectRegistry.register_unit_skills("bearer")
            make_unit("victim", "player2", "TestUnit", {
                position = { x = 3, y = 0, z = 0 },
                health = 5,
            })
            State.players.player1.deck = { "OnlyCard" }

            -- A second continuation on the SAME defeat -- the concrete,
            -- observable version of G1's "the NEXT continuation runs
            -- twice" failure mode. combat.lua's _finalize_defeat already
            -- has its OWN one-shot guard, so asserting only `completed`
            -- (on_complete's call count) would stay at 1 either way and
            -- mask a broken guard here -- this dummy continuation is what
            -- actually re-runs if Death's Whisper's done() fires twice.
            local dummy_runs = 0
            Events.on("on_unit_defeated", function(data)
                if data.continuations then
                    table.insert(data.continuations, function(done2)
                        dummy_runs = dummy_runs + 1
                        done2()
                    end)
                end
            end, { source_id = "test:deaths_whisper_second_continuation", priority = 4 })

            local completed = 0
            Combat.apply_damage("victim", 99, { source = "test" })
            Combat.process_defeat("victim", nil, function()
                completed = completed + 1
            end)

            -- No auto-resolver installed: the drain is parked on Death's
            -- Whisper's decision, unresolved, and the dummy continuation
            -- has not run yet.
            local entry = State.pending_decision
            assert.is_not_nil(entry)
            assert.are.equal("deaths_whisper", entry.type)
            assert.are.equal(0, dummy_runs)
            assert.are.equal(0, completed)

            -- Empty the deck, then invoke revalidate twice -- the "rescue
            -- path AND again at re-promotion" shape state.lua's own doc
            -- block describes for a rescue_on_clobber entry.
            State.players.player1.deck = {}
            local ok1 = entry.revalidate(entry)
            assert.is_false(ok1)
            assert.are.equal(1, dummy_runs, "first false revalidate call advances the drain once")
            assert.are.equal(1, completed)

            local ok2 = entry.revalidate(entry)
            assert.is_false(ok2)
            assert.are.equal(
                1,
                dummy_runs,
                "a second revalidate call on the same entry must not re-run the next continuation"
            )
            assert.are.equal(1, completed)

            -- on_refused and callback are the other two done()-calling
            -- paths on this entry -- the guard must cover all three.
            entry.on_refused()
            assert.are.equal(1, dummy_runs, "on_refused after revalidate already advanced must not re-advance")

            entry.callback(nil)
            assert.are.equal(1, dummy_runs, "callback after revalidate already advanced must not re-advance")
        end)
    end)

    -- =========================================================
    -- 8. Everlasting Heart
    -- =========================================================

    -- S220: the Heart has no handler of its own any more. A carrier is defeated by
    -- the ordinary Combat.process_defeat, which sends its card to its owner's hand
    -- (spec/s220_everlasting_heart_defeat_spec.lua). Until S220 every example below
    -- fired on_lethal_damage at the Heart's handler, which removed the unit
    -- itself; they now drive the defeat the way the game does (a direct
    -- process_defeat for a unit at 0, apply_damage + the defeat check otherwise)
    -- and assert the same outcomes.
    describe("Everlasting Heart", function()
        ---Lethal damage, then the defeat check and process_defeat -- the shape of
        ---every production damage caller.
        local function heart_kill(uid, amount)
            Combat.apply_damage(uid, amount, {}, function()
                if Combat.check_defeat(uid) then
                    Combat.process_defeat(uid, nil, function() end)
                end
            end)
        end

        it("returns non-Seeker relic bearer to hand on its defeat", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }

            make_unit("u1", "player1", "Warrior", {
                health = 0,
                attachments = { "Everlasting Heart" },
            })
            State.players.player1.hand = {}
            State.relic_deck = {}

            Combat.process_defeat("u1", nil, function() end)

            -- Unit should be removed from battlefield
            assert.is_nil(State.units.u1)
            -- Card should be in hand
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("Warrior", State.players.player1.hand[1])
            -- Heart returns to the bottom of the relic deck (§6 Losing
            -- Relics + §43 Everkeep precedent), NOT to relic_display.
            assert.are.equal(1, #State.relic_deck)
            assert.are.equal("Everlasting Heart", State.relic_deck[#State.relic_deck])
            assert.are.equal(0, #State.relic_display)

            CARD_DB = saved_db
        end)

        it("places Heart at the BOTTOM of the relic deck", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }

            make_unit("u1", "player1", "Warrior", {
                health = 0,
                attachments = { "Everlasting Heart" },
            })
            -- Pre-seed the deck so we can prove placement order.
            State.relic_deck = { "Dummy1", "Dummy2" }
            State.players.player1.hand = {}

            Combat.process_defeat("u1", nil, function() end)

            -- Bottom is index #deck (TTS convention used by Bridge.return_relic_to_deck).
            assert.are.equal(3, #State.relic_deck)
            assert.are.equal("Everlasting Heart", State.relic_deck[#State.relic_deck])
            -- Existing entries preserved in their relative order.
            assert.are.equal("Dummy1", State.relic_deck[1])
            assert.are.equal("Dummy2", State.relic_deck[2])

            CARD_DB = saved_db
        end)

        -- A3 (S22 carry-over): the death-position capture built
        -- `{unit.position[1], unit.position[2], unit.position[3]}` raw — a
        -- silent {nil,nil,nil} once the carrier's position was ever the
        -- keyed {x=,y=,z=} shape a forced move leaves behind (live: any
        -- Everlasting Heart carrier Knockback'd, Pulled, or Teleported before
        -- taking lethal damage hits this path). The husk then spawns with a
        -- lost position instead of the death spot. No backing standee here
        -- (getObjectFromGUID stubbed to nil for this guid) so the engine's
        -- logical unit.position is what actually gets read — the mock
        -- object's default getPosition() otherwise always resolves and would
        -- paper over the bug.
        it("captures the death position even when it's the keyed {x,y,z} shape", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }

            make_unit("u1", "player1", "Warrior", {
                health = 0,
                attachments = { "Everlasting Heart" },
                position = { x = 4, y = 1, z = 6 },
                guid = "guid_no_standee",
            })
            State.players.player1.hand = {}
            State.relic_deck = {}

            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_no_standee" then
                    return nil
                end
                return orig(guid)
            end

            local spawned
            Events.on("on_husk_spawned", function(data)
                spawned = data
            end, { source_id = "test_husk_spawn" })

            Combat.process_defeat("u1", nil, function() end)

            _G.getObjectFromGUID = orig
            assert.is_not_nil(spawned)
            assert.are.equal(4, spawned.position[1])
            assert.are.equal(6, spawned.position[3])
            Events.off("test_husk_spawn")

            CARD_DB = saved_db
        end)

        -- Item 2 (code review follow-up to A3): identical construct to
        -- Combat.process_defeat's death-position capture (combat_spec.lua's
        -- "nil position does not crash and is surfaced via a printToAll
        -- beacon"). Movement.xyz(nil) returns nil,nil,nil rather than
        -- raising, so an unreadable unit.position silently produces an
        -- EMPTY death_pos table instead of an error. Must not crash, and the
        -- condition must be surfaced via printToAll rather than vanish.
        it("nil position does not crash and is surfaced via a printToAll beacon", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }

            make_unit("u1", "player1", "Warrior", {
                health = 0,
                attachments = { "Everlasting Heart" },
                guid = "guid_no_standee",
            })
            State.units["u1"].position = nil
            State.players.player1.hand = {}
            State.relic_deck = {}

            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_no_standee" then
                    return nil
                end
                return orig(guid)
            end

            local msgs = {}
            local saved_print = _G.printToAll
            _G.printToAll = function(m)
                table.insert(msgs, m)
            end

            local ok = pcall(Combat.process_defeat, "u1", nil, function() end)

            _G.printToAll = saved_print
            _G.getObjectFromGUID = orig

            assert.is_true(ok, "a defeated Everlasting Heart carrier with a nil position must not crash")

            local beacon = nil
            for _, m in ipairs(msgs) do
                if type(m) == "string" and m:find("u1") then
                    beacon = m
                end
            end
            assert.is_not_nil(beacon, "a nil death position must be surfaced via printToAll, not vanish silently")

            CARD_DB = saved_db
        end)

        it("is pre-empted by Persist — bearer survives at 1 HP, Heart not returned", function()
            -- Behavior change (Persist Stage 1): Persist now resolves on the
            -- on_damage_about_to_be_dealt pipeline and, on "Yes", keeps the
            -- bearer at 1 HP, so on_lethal_damage never fires. Everlasting Heart
            -- (which hooks on_lethal_damage) is therefore pre-empted: no husk,
            -- no card-to-hand, no Heart-to-deck. The unit just exhausts.
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }

            make_unit("u1", "player1", "Warrior", {
                health = 10,
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
                attachments = { "Everlasting Heart" },
            })
            EffectRegistry.register_unit_skills("u1")
            State.players.player1.hand = {}
            State.relic_deck = {}
            State._decision_auto_resolver = function()
                return { persist = true }
            end

            Combat.apply_damage("u1", 10, {
                source = "attack",
                source_context = { attack_result = "hit" },
            }, function() end)

            -- Persist fired first: bearer survives, exhausted, still on board.
            assert.is_not_nil(State.units.u1)
            assert.are.equal(1, State.units.u1.health)
            assert.is_true(State.units.u1.exhausted)
            -- Everlasting Heart never triggered: nothing returned anywhere.
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(0, #State.relic_deck)

            State._decision_auto_resolver = nil
            CARD_DB = saved_db
        end)

        it("routes non-relic attachments to owner's discard", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }
            CARD_DB["Sword"] = { card_type = "attachment", echo_cost = 2 }

            make_unit("u1", "player1", "Warrior", {
                health = 0,
                attachments = { "Everlasting Heart", "Sword" },
            })
            State.players.player1.hand = {}
            State.players.player1.discard = {}
            State.relic_deck = {}

            Combat.process_defeat("u1", nil, function() end)

            -- Heart → deck, Sword → discard, unit card → hand.
            assert.are.equal("Everlasting Heart", State.relic_deck[#State.relic_deck])
            assert.are.equal(1, #State.players.player1.discard)
            assert.are.equal("Sword", State.players.player1.discard[1])
            assert.are.equal("Warrior", State.players.player1.hand[1])

            CARD_DB = saved_db
        end)

        -- The Heart is the ONLY path besides Combat._finalize_defeat that parks
        -- a LIVE standee back in its tray slot, and it was the only one not
        -- clearing the exhaust signal first. The orphan is permanent, not
        -- transient: the unit is dropped from State.units before the physical
        -- moves, so HudCompat.resync_activated_labels (which iterates
        -- pairs(State.units)) is structurally blind to this model, and
        -- Bridge.place_unit re-creates the unit with exhausted = false without
        -- repainting. Live symptom: a tray standee wearing a large amber
        -- "ACTIVATED" plate, and — once the card is re-deployed — a model
        -- asserting the unit is spent while the engine happily activates it.
        it("clears the ACTIVATED marker before parking the standee back in its tray", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }

            -- A standee already wearing the engine's marker, with TTS's real
            -- button semantics: indices start at 0 and removeButton renumbers
            -- every survivor after the removed one.
            local buttons = { { click_function = HudCompat.ACTIVATED_LABEL_CLICK_FN, index = 0 } }
            local condition_calls = {}
            local standee = {
                getPosition = function()
                    return { x = 4, y = 1, z = 6 }
                end,
                createButton = function() end,
                getButtons = function()
                    local snapshot = {}
                    for i, b in ipairs(buttons) do
                        snapshot[i] = { click_function = b.click_function, index = b.index }
                    end
                    return snapshot
                end,
                removeButton = function(index)
                    for i, b in ipairs(buttons) do
                        if b.index == index then
                            table.remove(buttons, i)
                            break
                        end
                    end
                    for i, b in ipairs(buttons) do
                        b.index = i - 1
                    end
                end,
                call = function(fn_name, params)
                    table.insert(condition_calls, { fn = fn_name, params = params })
                end,
            }

            make_unit("u1", "player1", "Warrior", {
                health = 0,
                exhausted = true,
                attachments = { "Everlasting Heart" },
                guid = "guid_heart_standee",
            })
            State.players.player1.hand = {}
            State.relic_deck = {}

            local orig_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_heart_standee" then
                    return standee
                end
                return orig_get(guid)
            end

            -- Ordering is part of the claim: once the model has been handed to
            -- return_standee_to_origin it is on its way to the tray, so the
            -- clear has to have happened by then.
            local parked, markers_at_park
            _G.Bridge = {
                return_standee_to_origin = function(guid)
                    parked = guid
                    markers_at_park = #buttons
                end,
            }

            Combat.process_defeat("u1", nil, function() end)

            _G.getObjectFromGUID = orig_get

            assert.are.equal("guid_heart_standee", parked, "precondition: the standee was actually parked")
            assert.are.equal(0, markers_at_park, "the marker must be gone BEFORE the model leaves for the tray")
            assert.are.equal(0, #buttons)
            -- The mod-side Activated flag is the other half of the exhaust
            -- signal, and the only half the 74 standee scripts that still render
            -- the icon respond to. -99 (not 0, which is the model's TOGGLE
            -- branch) is what clears it idempotently.
            --
            -- Filtered by fn: the same park also resets the HP bar (A4), whose
            -- two ModifyHealth calls come through this same obj.call. The claim
            -- under test here is the Activated flag only -- exactly one clear,
            -- with the right amount.
            local cond_only = {}
            for _, c in ipairs(condition_calls) do
                if c.fn == "ModifyCondition" then
                    table.insert(cond_only, c)
                end
            end
            assert.are.equal(1, #cond_only)
            assert.are.equal("Activated", cond_only[1].params.name)
            assert.are.equal(-99, cond_only[1].params.amount)

            CARD_DB = saved_db
        end)

        -- A4: the OTHER half of the very same park. Combat._finalize_defeat
        -- (combat.lua:986-1005) makes TWO calls before a standee goes home --
        -- HudCompat.reset_health and HudCompat.set_activated -- because the
        -- RSS_Model script keeps its own state.health.current (synced during
        -- combat via HudCompat.modify_health) and nothing between the death and
        -- the tray resets it. S24 fixed the set_activated half here and left the
        -- HP bar alone, so a Heart'd unit went back to its tray slot still
        -- reading e.g. 2/12 and the bar started the next deployment drifted from
        -- engine health.
        --
        -- The VALUE is the whole claim, not the call: the unit is dropped from
        -- State.units before the physical moves, so a fix that re-reads
        -- State.units[target_id].max_health at the park site gets nil (or
        -- throws).
        --
        -- DRIVEN THROUGH THE REAL Combat.apply_damage, and with the REAL
        -- CARD_DB["Everlasting Heart"] (cards.lua:2581 — Regeneration 3 +
        -- Max Health 5). Both were wrong in the first version of this spec and
        -- each hid a live defect:
        --
        --   * Firing Events.fire("on_lethal_damage", ...) directly skips
        --     apply_damage's own tail (_after_lethal, combat.lua:539). That tail
        --     runs THREE statements after the handler on a real kill and re-
        --     damaged the very bar the handler had just restored. Measured
        --     pre-fix on a 3 HP carrier taking 4: -9999, +10, then -4 → the
        --     model went to the tray reading 6/10.
        --   * Stubbing the card to `{ card_type = "relic", echo_cost = 0 }`
        --     deletes its skills — but the Heart IS the +HP source, so the stub
        --     removed the only thing that makes the capture point observable.
        --     With the stub, unequip_attachment changes no max and pre- vs post-
        --     unequip capture read the same number. With the real card the
        --     carrier is 15/15 while equipped and 10 after the unequip, so
        --     capturing one line earlier parks the model at 15/10 (G5: fixtures
        --     must match the real CARD_DB shape).
        it("resets the standee HP bar to max_health, and the damage tail must not re-damage it", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }

            local calls = {}
            local health_calls_made = 0
            local standee = {
                getPosition = function()
                    return { x = 4, y = 1, z = 6 }
                end,
                createButton = function() end,
                getButtons = function()
                    return {}
                end,
                removeButton = function() end,
                call = function(fn_name, params)
                    table.insert(calls, { fn = fn_name, params = params or {} })
                    if fn_name == "ModifyHealth" then
                        health_calls_made = health_calls_made + 1
                    end
                end,
            }

            local orig_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_heart_hp_bar" then
                    return standee
                end
                return orig_get(guid)
            end

            make_unit("u1", "player1", "Warrior", {
                stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "5/2", rng = 6 },
                guid = "guid_heart_hp_bar",
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Everlasting Heart"))
            assert.are.equal(15, State.units.u1.max_health, "precondition: the Heart's Max Health 5 is live")

            State.units.u1.health = 3
            State.players.player1.hand = {}
            State.relic_deck = {}

            -- Only what the killing blow does matters; drop the equip's own
            -- ModifyMaxHealth/ModifyHealth pair.
            calls = {}
            health_calls_made = 0

            -- Ordering is part of the claim, same as the marker: once the model
            -- has been handed to return_standee_to_origin it is on its way to
            -- the tray, so the bar has to already be full AND nothing may touch
            -- it afterwards.
            local parked, health_calls_at_park
            _G.Bridge = {
                return_standee_to_origin = function(guid)
                    parked = guid
                    health_calls_at_park = health_calls_made
                end,
            }

            heart_kill("u1", 4)

            _G.getObjectFromGUID = orig_get

            assert.are.equal("guid_heart_hp_bar", parked, "precondition: the standee was actually parked")
            assert.is_nil(State.units.u1, "precondition: the unit is gone from State by the park site")

            local health = {}
            for _, c in ipairs(calls) do
                if c.fn == "ModifyHealth" then
                    table.insert(health, c.params)
                end
            end
            -- HudCompat.reset_health floors the bar at 0 first, then adds exactly
            -- max_health back. Order matters (hud_compat.lua:32-42): reversing it
            -- pushes current well beyond max. S220: the damage tail's -4 now runs
            -- BEFORE the defeat (the unit is still on the table during the tail;
            -- process_defeat runs in the caller), so the reset pair is the LAST
            -- write and the bar goes home full. Before S220 the Heart's handler
            -- reset first and the tail had to be kept from re-damaging it.
            assert.are.equal(3, #health, "the hit's -4, then the floor-then-restore pair, and nothing else")
            assert.are.equal(-4, health[1].amount, "the hit lands on the bar first")
            assert.are.equal(-9999, health[2].amount)
            -- S220: the ordinary defeat resets the bar to the max the unit died
            -- with (15, the Heart still on: the sweep does not unequip), exactly
            -- as for any Max Health carrier; the next deployment converges the
            -- model on the new unit's statline (Bridge, HudCompat.set_health).
            -- Before S220 the Heart's own handler unequipped first and reset to
            -- the post-unequip 10.
            assert.are.equal(15, health[3].amount, "the bar is restored to the max the unit died with")
            assert.are.equal(3, health_calls_at_park, "the HP bar must be full BEFORE the model leaves for the tray")
            assert.are.equal(#health, health_calls_at_park, "nothing touches the bar after the model is parked")

            CARD_DB = saved_db
        end)

        -- A4 review, SHOULD-FIX: the Heart nils State.units[target_id] but never
        -- touched State.current_activation. Combat._finalize_defeat tears that
        -- down precisely because a phantom activation is a FREEZE, not a
        -- cosmetic leak: Phases._prompt_action early-returns silently on the nil
        -- unit and every tail that only tests `if State.current_activation then`
        -- reads it as truthy and never hands off. This engine knows the failure
        -- mode by name --
        -- Last Wail's `finish` calls it "freezing the UI on a turn nobody can
        -- resume" (legacies.lua). Live shape: a Heart carrier attacks an
        -- adjacent enemy on its own turn and dies to the §6.6 retaliation.
        it("tears the activation down when the carrier dies during its own turn", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }

            make_unit("u1", "player1", "Warrior", {
                health = 3,
                attachments = { "Everlasting Heart" },
            })
            State.players.player1.hand = {}
            State.relic_deck = {}
            setup_activation("u1")
            State.activation_order.last_player = nil

            heart_kill("u1", 4)

            assert.is_nil(State.units.u1, "precondition: the carrier was defeated and left the table")
            assert.is_nil(
                State.current_activation,
                "a current_activation pointing at a unit that is gone from State.units freezes the turn"
            )
            assert.are.equal(
                "player1",
                State.activation_order.last_player,
                "last_player has to be recorded here -- Actions.end_activation would see a nil unit by then"
            )

            CARD_DB = saved_db
        end)

        it("leaves an unrelated activation alone", function()
            -- The teardown is conditional, exactly as in _finalize_defeat: a
            -- Heart carrier killed by SOMEONE ELSE'S attack (the common case --
            -- it is the defender) must not cancel the attacker's turn.
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }

            make_unit("u1", "player1", "Warrior", {
                health = 3,
                attachments = { "Everlasting Heart" },
            })
            make_unit("attacker", "player2", "Warrior")
            State.players.player1.hand = {}
            State.relic_deck = {}
            setup_activation("attacker")

            heart_kill("u1", 4)

            assert.is_nil(State.units.u1)
            assert.is_not_nil(State.current_activation, "the attacker's activation survives its victim")
            assert.are.equal("attacker", State.current_activation.unit_id)

            CARD_DB = saved_db
        end)

        it("a standee whose obj.call throws does not strand the rest of the defeat", function()
            -- The HP-bar reset and the Activated clear are guarded because the
            -- defeat still has the standee, the Heart card and the unit card to
            -- move. A stale-userdata NRE in a bare obj.call would abort the defeat
            -- mid-flight and leave the standee on the battlefield (S220: the
            -- defeat sweep's reset_health is pcall'd, as the Heart's park was).
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }

            local standee = {
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                createButton = function() end,
                getButtons = function()
                    return {}
                end,
                removeButton = function() end,
                call = function()
                    error("stale userdata: CLR NRE on ModifyCondition")
                end,
            }

            make_unit("u1", "player1", "Warrior", {
                health = 0,
                exhausted = true,
                attachments = { "Everlasting Heart" },
                guid = "guid_dead_wrapper",
            })
            State.players.player1.hand = {}
            State.relic_deck = {}

            local orig_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_dead_wrapper" then
                    return standee
                end
                return orig_get(guid)
            end
            local parked
            _G.Bridge = {
                return_standee_to_origin = function(guid)
                    parked = guid
                end,
            }

            local ok = pcall(Combat.process_defeat, "u1", nil, function() end)

            _G.getObjectFromGUID = orig_get

            assert.is_true(ok, "a dead standee wrapper must not abort the defeat")
            assert.are.equal("guid_dead_wrapper", parked, "the standee must still be parked")
            assert.are.equal("Warrior", State.players.player1.hand[1])

            CARD_DB = saved_db
        end)

        it("does not trigger for Seekers", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["TestSeeker"] = { card_type = "seeker", rank = "seeker", echo_cost = 0 }
            CARD_DB["Everlasting Heart"] = { card_type = "relic", echo_cost = 0 }

            make_unit("s1", "player1", "TestSeeker", {
                health = 0,
                attachments = { "Everlasting Heart" },
            })
            State.players.player1.hand = {}
            State.players.player1.seeker_zone = {}

            Combat.process_defeat("s1", nil, function() end)

            -- S220: a Seeker carrier is defeated as a Seeker -- its Seeker zone,
            -- never the hand (before S220: the handler left the unit alone).
            assert.is_nil(State.units.s1)
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.same({ "TestSeeker" }, State.players.player1.seeker_zone)

            CARD_DB = saved_db
        end)

        it("does not trigger without Everlasting Heart equipped", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", rank = "elite", echo_cost = 4 }

            make_unit("u1", "player1", "Warrior", {
                health = 0,
                attachments = {},
            })
            State.players.player1.hand = {}
            State.players.player1.discard = {}

            Combat.process_defeat("u1", nil, function() end)

            -- No Heart: the ordinary defeat, card to the discard (before S220
            -- this asserted the Heart's handler left a non-carrier alone).
            assert.is_nil(State.units.u1)
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.same({ "Warrior" }, State.players.player1.discard)

            CARD_DB = saved_db
        end)
    end)

    -- =========================================================
    -- on_item_equipped / on_item_destroyed events in registry
    -- =========================================================

    describe("item events in EffectRegistry", function()
        it("fires on_item_equipped when equipping non-relic", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Sword"] = {
                card_type = "attachment",
                echo_cost = 2,
                skills = { { name = "Power", level = 1 } },
            }

            make_unit("u1", "player1", "TestUnit")
            local fired = false
            Events.on("on_item_equipped", function(data)
                fired = true
                assert.are.equal("u1", data.unit_id)
                assert.are.equal("Sword", data.item_name)
            end, { source_id = "test_equip" })

            EffectRegistry.equip_attachment("u1", "Sword")
            assert.is_true(fired)

            CARD_DB = saved_db
        end)

        it("does not fire on_item_equipped for relics", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["TestRelic"] = {
                card_type = "relic",
                echo_cost = 0,
                skills = {},
            }

            make_unit("u1", "player1", "TestUnit")
            local fired = false
            Events.on("on_item_equipped", function()
                fired = true
            end, { source_id = "test_equip_relic" })

            EffectRegistry.equip_attachment("u1", "TestRelic")
            assert.is_false(fired)

            CARD_DB = saved_db
        end)

        it("fires on_item_destroyed when unequipping non-relic", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Sword"] = {
                card_type = "attachment",
                echo_cost = 2,
                skills = { { name = "Power", level = 1 } },
            }

            make_unit("u1", "player1", "TestUnit")
            EffectRegistry.equip_attachment("u1", "Sword")

            local fired = false
            Events.on("on_item_destroyed", function(data)
                fired = true
                assert.are.equal("u1", data.unit_id)
                assert.are.equal("Sword", data.item_name)
            end, { source_id = "test_destroy" })

            EffectRegistry.unequip_attachment("u1", "Sword")
            assert.is_true(fired)

            CARD_DB = saved_db
        end)
    end)

    -- =========================================================
    -- 9. Andravon's Protection
    -- =========================================================

    describe("Andravon's Protection", function()
        before_each(function()
            Legacies.register("player1", "Andravon's Protection")
        end)

        -- S24 Stage 8. The pre-sweep handler raised a BARE decision from inside
        -- the SYNCHRONOUS on_damage_about_to_be_dealt pipeline and then edited
        -- payload.amount from its callback, so the reduction landed AFTER
        -- Combat.apply_damage had already read the amount and applied the hit.
        -- The old specs fired Events.fire_pipeline directly and asserted
        -- payload.amount -- the one number the broken code got right and the
        -- player never saw. Everything below drives the real 4-arg
        -- Combat.apply_damage and asserts HP.
        it("prevents up to 3 damage BEFORE it lands when a card is discarded", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })

            local prompted = nil
            State._decision_auto_resolver = function(d)
                prompted = d
                return { card_name = "Card1" }
            end

            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)

            assert.is_not_nil(prompted, "the reaction must be offered")
            assert.are.equal("andravons_protection", prompted.type)
            assert.are.equal("player1", prompted.player_key, "the ALLY's owner answers, not the attacker")
            assert.are.equal(3, prompted.context.prevent)
            assert.are.equal(1, completed)
            assert.are.equal(
                8,
                State.units.ally1.health,
                "10 - (5 - 3 prevented). 5 HP means the reduction landed after the damage"
            )
            assert.are.equal(0, #State.players.player1.hand)
        end)

        -- THE decisive test for the fatal bug, and the only one that is red
        -- against the pre-sweep handler. Every spec that answers through
        -- State._decision_auto_resolver resolves the prompt INLINE, inside
        -- Events.fire_pipeline -- which is exactly the ordering the broken
        -- code needed to look correct. Answer it the way a real player does
        -- instead (apply_damage returns with the prompt still on screen, the
        -- click lands later) and the difference is the whole feature:
        --   pre-sweep: apply_damage applies 5 immediately -> 5 HP, and the
        --              answer edits a payload nobody reads again.
        --   now:       the drain SUSPENDS at 10 HP, the answer lands, and 2
        --              damage is applied -> 8 HP.
        it("suspends the damage until the player answers, then applies the reduced hit", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })

            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)

            assert.is_not_nil(State.pending_decision, "the prompt must still be up when apply_damage returns")
            assert.are.equal("andravons_protection", State.pending_decision.type)
            assert.are.equal(10, State.units.ally1.health, "no damage may land while the reaction is unanswered")
            assert.are.equal(0, completed, "the damage drain must not have advanced yet")

            State.resolve_decision({ card_name = "Card1" })

            assert.are.equal(1, completed)
            assert.are.equal(8, State.units.ally1.health, "10 - (5 - 3 prevented)")
            assert.are.equal(0, #State.players.player1.hand)
            assert.is_nil(State.pending_decision)
        end)
        it("prevents no more than the incoming damage", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })
            local seen = nil
            State._decision_auto_resolver = function(d)
                seen = d.context.prevent
                return { card_name = "Card1" }
            end
            Combat.apply_damage("ally1", 2, { source = "spell" }, function() end)
            assert.are.equal(2, seen)
            assert.are.equal(10, State.units.ally1.health)
        end)

        it("declining leaves the full damage and the card in hand", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })
            State._decision_auto_resolver = function()
                return nil
            end
            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)
            assert.are.equal(1, completed)
            assert.are.equal(5, State.units.ally1.health)
            assert.are.equal(1, #State.players.player1.hand)
        end)

        -- G7: payload.continuations is seeded only when the caller passes
        -- on_complete, so splash / area ticks (ruled bare) can never offer
        -- this. Short-circuit rather than queue a continuation nobody drains.
        it("does not offer on a bare 3-arg apply_damage", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })
            local offered = false
            State._decision_auto_resolver = function()
                offered = true
                return nil
            end
            Combat.apply_damage("ally1", 5, { source = "spell" })
            assert.is_false(offered)
            assert.are.equal(5, State.units.ally1.health)
        end)

        -- G1 rule (i)+(ii): done() is now reachable ONLY from inside the
        -- decision callback, so an unrenderable prompt without on_refused
        -- stalls the whole damage/defeat chain (measured c3 == 0 for Persist).
        it("on_refused advances the damage drain exactly once", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })
            local raised = nil
            State._on_pending_decision = function(d)
                if d.type == "andravons_protection" then
                    raised = d
                    error("simulated HUD render failure")
                end
            end
            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)
            State._on_pending_decision = nil

            assert.is_not_nil(raised, "the prompt must have been attempted")
            assert.is_function(raised.on_refused)
            assert.are.equal(1, completed, "the drain must advance exactly once — not zero (frozen), not twice (S19)")
            assert.are.equal(5, State.units.ally1.health, "a refused prevention lets the full hit through")
            assert.is_nil(State.pending_decision, "the unrenderable prompt must not stay slotted")
            assert.are.equal(
                1,
                #State.players.player1.hand,
                "nothing was discarded for a prevention that never happened"
            )
        end)

        it("does not trigger for opponent units", function()
            State.players.player1.hand = { "Card1" }
            make_unit("enemy1", "player2", "TestUnit", { health = 10 })
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Combat.apply_damage("enemy1", 5, { source = "spell" }, function() end)
            assert.is_false(decision_fired)
            assert.are.equal(5, State.units.enemy1.health)
        end)

        it("does not trigger when hand is empty", function()
            State.players.player1.hand = {}
            make_unit("ally1", "player1", "TestUnit", { health = 10 })
            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end
            Combat.apply_damage("ally1", 5, { source = "spell" }, function() end)
            assert.is_false(decision_fired)
        end)

        -- =====================================================
        -- THE DISPLACEMENT HOLE (S24 Stage 8 adversarial pass)
        -- =====================================================
        -- G1's on_refused is only *reachable* on the displacement path for a
        -- QUEUED entry: state.lua:332 gates the whole DROP branch (and with it
        -- the should_refuse_displaced computation) on `displaced._queued`, and
        -- `_queued` is stamped by State.enqueue_decision alone. This prompt was
        -- raised with a plain State.set_pending_decision, so a displacement
        -- dropped it with NO chain-back: finish() never ran, done() never ran,
        -- and Combat.apply_damage's continuation drain stalled forever.
        --
        -- The existing "on_refused advances the damage drain exactly once" test
        -- above cannot see this — it exercises the UNRENDERABLE route, where
        -- set_pending_decision's own hook-throw branch fires on_refused
        -- directly and never consults `_queued`. Both routes need covering.
        it("advances the damage drain exactly once when the prompt is DISPLACED", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })

            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)
            assert.are.equal("andravons_protection", State.pending_decision.type)
            assert.are.equal(0, completed)

            -- Any unrelated raiser takes the slot with a plain raise.
            State.set_pending_decision({ type = "zz_displacer", callback = function() end })

            assert.are.equal(
                1,
                completed,
                "measured 0 before the fix: no damage, no on_damage_dealt, no attack tail, no action prompt"
            )
            assert.are.equal(5, State.units.ally1.health, "a lost prevention lets the full hit through")
            assert.are.equal(1, #State.players.player1.hand, "nothing was discarded for a prevention that never ran")
            assert.are.equal("zz_displacer", State.pending_decision.type, "the displacer keeps the slot")

            -- And exactly once: the displacer resolving must not re-advance it.
            State.resolve_decision(nil)
            assert.are.equal(1, completed, "not twice (S19)")
        end)

        -- Queue semantics for a continuation raised mid-drain: a busy slot must
        -- make this WAIT, not clobber. The plain raise did the opposite —
        -- it overwrote whoever was on screen.
        it("waits behind a live prompt instead of clobbering it", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })
            State.set_pending_decision({ type = "zz_incumbent", callback = function() end })

            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)

            assert.are.equal("zz_incumbent", State.pending_decision.type, "the incumbent must not be clobbered")
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("andravons_protection", State._decision_queue[1].type)
            assert.are.equal(0, completed, "the damage drain stays suspended while we wait our turn")

            State.resolve_decision(nil)

            assert.are.equal("andravons_protection", State.pending_decision.type, "promoted once the slot frees")
            assert.are.equal(10, State.units.ally1.health, "still no damage — the reaction is only now being offered")

            State.resolve_decision({ card_name = "Card1" })
            assert.are.equal(1, completed)
            assert.are.equal(8, State.units.ally1.health, "10 - (5 - 3 prevented)")
        end)

        -- A queued entry can sit across other decisions, so its preconditions
        -- can go stale before it is promoted. The drain drops a revalidate
        -- ==false entry SILENTLY, with no on_refused (state.lua:866-868) — so
        -- the revalidate itself owes finish(), or the stall comes straight back.
        it("advances the damage drain exactly once when it goes stale in the queue", function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })
            State.set_pending_decision({ type = "zz_incumbent", callback = function() end })

            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)
            assert.are.equal(1, #State._decision_queue)

            -- The hand empties while we are queued (another discard effect).
            State.players.player1.hand = {}
            State.resolve_decision(nil)

            assert.is_nil(State.pending_decision, "a stale offer must not be shown")
            assert.are.equal(0, #State._decision_queue)
            assert.are.equal(1, completed, "the silent-drop path must still complete the continuation")
            assert.are.equal(5, State.units.ally1.health)
        end)
    end)

    -- =========================================================
    -- 10. Caldera's Fist
    -- =========================================================

    describe("Caldera's Fist", function()
        local saved_db

        before_each(function()
            Legacies.register("player1", "Caldera's Fist")
            saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Sword"] = { card_type = "attachment", echo_cost = 2, skills = {} }
            CARD_DB["Shield"] = { card_type = "attachment", echo_cost = 2, skills = {} }
            CARD_DB["Relic Blade"] = { card_type = "relic", echo_cost = 2, skills = {} }
        end)

        after_each(function()
            CARD_DB = saved_db
        end)

        ---Resolve the calderas_fist prompt by picking the option whose LABEL
        ---contains `needle` (the panel resolves { card_name = entry.name }, and
        ---`name` is an opaque key). Every other decision type declines.
        ---@param needle string
        ---@param captured table|nil Receives .decision
        local function pick_option(needle, captured)
            State._decision_auto_resolver = function(d)
                if d.type ~= "calderas_fist" then
                    return nil
                end
                if captured then
                    captured.decision = d
                end
                for _, opt in ipairs(d.context.options) do
                    if opt.label:find(needle, 1, true) then
                        return { card_name = opt.name }
                    end
                end
                return nil
            end
        end

        ---@param captured table|nil
        local function decline_all(captured)
            State._decision_auto_resolver = function(d)
                if captured and d.type == "calderas_fist" then
                    captured.decision = d
                end
                return nil
            end
        end

        -- S24 Stage 8: same fatal staleness as Andravon's Protection — the
        -- modifier was written to payload.amount from the callback of a bare
        -- decision raised inside a synchronous pipeline handler, i.e. after
        -- the damage had already been applied. Assert HP, not payload.amount.
        -- The decisive test (see the twin in Andravon's Protection): answered
        -- LATE, the way a real click arrives, rather than inline through
        -- State._decision_auto_resolver -- which is the ordering that made the
        -- pre-sweep handler look correct under busted.
        --   pre-sweep: apply_damage applies 5 immediately -> 5 HP, and the
        --              answer edits a payload nobody reads again.
        --   now:       the drain SUSPENDS at 10 HP, the answer lands, and 7
        --              damage is applied -> 3 HP.
        it("suspends the damage until the player answers, then applies the modified hit", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })

            local completed = 0
            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)

            assert.is_not_nil(State.pending_decision, "the prompt must still be up when apply_damage returns")
            assert.are.equal("calderas_fist", State.pending_decision.type)
            assert.are.equal(10, State.units.target.health, "no damage may land while the reaction is unanswered")
            assert.are.equal(0, completed)
            assert.are.same(
                { "Sword" },
                State.units.attacker.attachments,
                "the item is spent on answering, not on asking"
            )

            local plus_option = nil
            for _, opt in ipairs(State.pending_decision.context.options) do
                if opt.label == "Sword (+2 dmg)" then
                    plus_option = opt.name
                end
            end
            assert.is_not_nil(plus_option)
            State.resolve_decision({ card_name = plus_option })

            assert.are.equal(1, completed)
            assert.are.equal(3, State.units.target.health, "10 - (5 + 2)")
            assert.are.equal(0, #State.units.attacker.attachments)
            assert.is_nil(State.pending_decision)
        end)
        it("destroys the chosen item and adds 2 damage BEFORE it lands", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            local captured = {}
            pick_option("Sword (+2 dmg)", captured)

            local completed = 0
            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)

            assert.is_not_nil(captured.decision, "the reaction must be offered")
            assert.are.equal("player1", captured.decision.player_key)
            assert.is_true(captured.decision.context.is_attack)
            assert.are.equal(
                "Sword (+2 dmg)",
                captured.decision.context.options[1].label,
                "the useful sign leads when it is OUR swing"
            )
            assert.are.equal(1, completed)
            assert.are.equal(3, State.units.target.health, "10 - (5 + 2). 5 HP means the modifier was stale")
            assert.are.equal(0, #State.units.attacker.attachments)
        end)

        it("destroys the chosen item and subtracts 2 damage on an incoming attack", function()
            make_unit("attacker", "player2", "TestUnit")
            make_unit("defender", "player1", "TestUnit", { health = 10, attachments = { "Shield" } })
            local captured = {}
            pick_option("Shield (-2 dmg)", captured)

            Combat.apply_damage("defender", 5, { source = "attack", source_unit_id = "attacker" }, function() end)

            assert.is_false(captured.decision.context.is_attack)
            assert.are.equal(
                "Shield (-2 dmg)",
                captured.decision.context.options[1].label,
                "the useful sign leads when we are the one being hit"
            )
            assert.are.equal(7, State.units.defender.health)
            assert.are.equal(0, #State.units.defender.attachments)
        end)

        -- The pre-sweep handler destroyed whichever item `ipairs` yielded
        -- first and gave the player no say, so a unit carrying two items lost
        -- an arbitrary one.
        it("offers every equipped item, and destroys the one the player picked", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword", "Shield" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            local captured = {}
            pick_option("Shield (+2 dmg)", captured)

            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function() end)

            assert.are.equal(4, #captured.decision.context.options, "2 items x (+2 / -2)")
            assert.are.same(
                { "Sword" },
                State.units.attacker.attachments,
                "the item the PLAYER picked is the one destroyed"
            )
            assert.are.equal(3, State.units.target.health)
        end)

        it("never offers a relic", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Relic Blade" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            local captured = {}
            decline_all(captured)

            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function() end)

            assert.is_nil(captured.decision)
            assert.are.same({ "Relic Blade" }, State.units.attacker.attachments)
        end)

        it("never offers a card that is not an attachment at all", function()
            CARD_DB["Weird Card"] = { card_type = "spell", echo_cost = 1 }
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Weird Card" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            local captured = {}
            decline_all(captured)

            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function() end)

            assert.is_nil(captured.decision, 'the pre-sweep filter was ~= "relic", which admitted any non-relic row')
        end)

        it("declining destroys nothing and leaves the damage alone", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            decline_all(nil)

            local completed = 0
            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed)
            assert.are.equal(5, State.units.target.health)
            assert.are.same({ "Sword" }, State.units.attacker.attachments)
        end)

        it("does not trigger for non-attack damage", function()
            make_unit("ally", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("victim", "player2", "TestUnit", { health = 10 })
            local captured = {}
            decline_all(captured)

            Combat.apply_damage("victim", 5, { source = "spell", source_unit_id = "ally" }, function() end)

            assert.is_nil(captured.decision)
        end)

        it("does not offer on a bare 3-arg apply_damage", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            local captured = {}
            decline_all(captured)

            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" })

            assert.is_nil(captured.decision)
            assert.are.equal(5, State.units.target.health)
        end)

        it("on_refused advances the damage drain exactly once", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            local raised = nil
            State._on_pending_decision = function(d)
                if d.type == "calderas_fist" then
                    raised = d
                    error("simulated HUD render failure")
                end
            end
            local completed = 0
            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)
            State._on_pending_decision = nil

            assert.is_not_nil(raised, "the prompt must have been attempted")
            assert.is_function(raised.on_refused)
            assert.are.equal(1, completed, "the drain must advance exactly once — not zero (frozen), not twice (S19)")
            assert.are.equal(5, State.units.target.health)
            assert.are.same({ "Sword" }, State.units.attacker.attachments, "no item is destroyed for a lost prompt")
            assert.is_nil(State.pending_decision)
        end)

        -- The twin of Andravon's Protection's displacement block — same hole,
        -- same measurement. See the long comment there for why the existing
        -- unrenderable-route test cannot reach it.
        it("advances the damage drain exactly once when the prompt is DISPLACED", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })

            local completed = 0
            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)
            assert.are.equal("calderas_fist", State.pending_decision.type)
            assert.are.equal(0, completed)

            State.set_pending_decision({ type = "zz_displacer", callback = function() end })

            assert.are.equal(1, completed, "measured 0 before the fix — the whole attack chain stalled")
            assert.are.equal(5, State.units.target.health, "unmodified damage lands")
            assert.are.same({ "Sword" }, State.units.attacker.attachments, "no item spent on a prompt nobody answered")

            State.resolve_decision(nil)
            assert.are.equal(1, completed, "not twice (S19)")
        end)

        it("waits behind a live prompt instead of clobbering it", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            State.set_pending_decision({ type = "zz_incumbent", callback = function() end })

            local completed = 0
            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)

            assert.are.equal("zz_incumbent", State.pending_decision.type)
            assert.are.equal("calderas_fist", State._decision_queue[1].type)
            assert.are.equal(0, completed)

            State.resolve_decision(nil)
            assert.are.equal("calderas_fist", State.pending_decision.type)
            assert.are.equal(10, State.units.target.health)
        end)

        -- Stale-in-the-queue: the item is gone by the time we would be
        -- promoted, so there is nothing left to offer. revalidate must
        -- complete the continuation itself — the drain's drop is silent.
        it("advances the damage drain exactly once when the item is gone by promotion time", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            State.set_pending_decision({ type = "zz_incumbent", callback = function() end })

            local completed = 0
            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)
            assert.are.equal(1, #State._decision_queue)

            State.units.attacker.attachments = {}
            State.resolve_decision(nil)

            assert.is_nil(State.pending_decision, "an option list with nothing left in it must not be shown")
            assert.are.equal(1, completed)
            assert.are.equal(5, State.units.target.health)
        end)

        -- The option list is rebuilt at PROMOTION time, not frozen at raise
        -- time, and `by_key` is rebuilt with it — otherwise a click resolves
        -- against a render the player never saw.
        it("re-renders the option list from the live board when it is promoted late", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword", "Shield" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })
            State.set_pending_decision({ type = "zz_incumbent", callback = function() end })

            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function() end)
            assert.are.equal(4, #State._decision_queue[1].context.options, "2 items x (+2 / -2) at raise time")

            State.units.attacker.attachments = { "Shield" }
            State.resolve_decision(nil)

            local opts = State.pending_decision.context.options
            assert.are.equal(2, #opts, "the Sword is gone; only the Shield's two signs remain")
            assert.are.equal("Shield (+2 dmg)", opts[1].label)
            assert.are.equal("Shield", State.pending_decision.context.item_name, "the headline item follows the list")

            State.resolve_decision({ card_name = opts[1].name })
            assert.are.equal(3, State.units.target.health, "10 - (5 + 2) — the click resolved against the NEW list")
            assert.are.equal(0, #State.units.attacker.attachments)
        end)

        -- =====================================================
        -- Answer-time precondition re-check
        -- =====================================================
        --
        -- S24 Stage 8 adversarial pass: this was the only one of the nine
        -- converted types that did not re-check its own precondition at ANSWER
        -- time. `revalidate` covers the entry only while it sits in the queue;
        -- once the prompt is on screen nothing re-checks it, and the prompt is
        -- suspending a damage drain that other effects run underneath.
        --
        -- The callback called EffectRegistry.unequip_attachment and DISCARDED
        -- its return value, then applied payload.amount ± 2 unconditionally.
        -- unequip_attachment returns false — and returns BEFORE firing
        -- on_item_destroyed (registry.lua:588-590) — when the item is not on
        -- the unit. So an item that went away while the prompt was up gave the
        -- modifier for free, on both signs: the card's entire printed cost
        -- ("destroy an item equipped to it") skipped.
        local function pick_label(label)
            for _, opt in ipairs(State.pending_decision.context.options) do
                if opt.label == label then
                    return opt.name
                end
            end
            return nil
        end

        it("applies no −2 when the picked item was destroyed while the prompt was up", function()
            make_unit("attacker", "player2", "TestUnit")
            make_unit("defender", "player1", "TestUnit", { health = 10, attachments = { "Shield" } })

            local completed = 0
            Combat.apply_damage("defender", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)

            assert.are.equal("calderas_fist", State.pending_decision.type)
            local minus = pick_label("Shield (-2 dmg)")
            assert.is_not_nil(minus)

            -- Something else destroys the Shield while the prompt is on screen.
            EffectRegistry.unequip_attachment("defender", "Shield")

            State.resolve_decision({ card_name = minus })

            assert.are.equal(1, completed, "the damage drain must still advance exactly once")
            assert.are.equal(
                5,
                State.units.defender.health,
                "no destruction means no modifier — 7 HP is the printed cost being skipped"
            )
            assert.is_nil(State.pending_decision)
        end)

        it("applies no +2 when the picked item was destroyed while the prompt was up", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })

            local destroyed = 0
            Events.on("on_item_destroyed", function()
                destroyed = destroyed + 1
            end, { source_id = "spec:item_destroyed_spy", priority = 5 })

            local completed = 0
            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function()
                completed = completed + 1
            end)

            local plus = pick_label("Sword (+2 dmg)")
            assert.is_not_nil(plus)

            EffectRegistry.unequip_attachment("attacker", "Sword")
            assert.are.equal(1, destroyed, "the other effect's destruction")

            State.resolve_decision({ card_name = plus })

            assert.are.equal(1, completed)
            assert.are.equal(5, State.units.target.health, "10 − 5, with no +2")
            assert.are.equal(
                1,
                destroyed,
                "the stale unequip returns before on_item_destroyed — Hammerhaft's Heritage must not pay out again"
            )
        end)

        it("does not fall back to a DIFFERENT item when the picked one is gone", function()
            make_unit("attacker", "player1", "TestUnit", { attachments = { "Sword", "Shield" } })
            make_unit("target", "player2", "TestUnit", { health = 10 })

            Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function() end)

            local plus = pick_label("Sword (+2 dmg)")
            assert.is_not_nil(plus)

            EffectRegistry.unequip_attachment("attacker", "Sword")
            State.resolve_decision({ card_name = plus })

            assert.are.same(
                { "Shield" },
                State.units.attacker.attachments,
                "a declined pick spends nothing — the untouched item stays equipped"
            )
            assert.are.equal(5, State.units.target.health)
        end)
    end)

    -- =========================================================
    -- 11. Divine Retribution
    -- =========================================================

    describe("Divine Retribution", function()
        before_each(function()
            Legacies.register("player1", "Divine Retribution")
        end)

        it("triggers when attack damage is fully prevented", function()
            make_unit("ally1", "player1", "TestUnit", { position = { x = 0, y = 0, z = 0 } })
            make_unit("retaliator", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "5/2", rng = 6 },
            })
            make_unit("attacker", "player2", "TestUnit", {
                position = { x = 0.5, y = 0, z = 0 },
                health = 20,
            })

            Combat._die_override = 15
            local retribution_fired = false
            State._decision_auto_resolver = function()
                retribution_fired = true
                return { attack = true, retaliator_id = "retaliator" }
            end

            Events.fire("on_damage_prevented", {
                target_id = "ally1",
                original_amount = 5,
                source = "attack",
                source_unit_id = "attacker",
            })

            assert.is_true(retribution_fired)
            -- Attacker should have taken damage
            assert.is_true(State.units.attacker.health < 20)
        end)

        it("does not trigger for spell damage prevention", function()
            make_unit("ally1", "player1", "TestUnit")

            local decision_fired = false
            State._decision_auto_resolver = function()
                decision_fired = true
                return nil
            end

            Events.fire("on_damage_prevented", {
                target_id = "ally1",
                original_amount = 5,
                source = "spell",
                source_unit_id = "enemy1",
            })

            assert.is_false(decision_fired)
        end)

        -- =====================================================
        -- "…that ally may perform an attack against that enemy"
        -- =====================================================
        -- "That ally" is the ally whose damage was prevented. The pre-sweep
        -- handler EXCLUDED it (`uid ~= data.target_id`) and swung with
        -- whichever OTHER owned unit pairs() happened to yield first — same
        -- bug class as Relentless Surge (S23), which moved the wrong unit.
        -- Every test below is decisive: it distinguishes the defended ally
        -- from another ally that is equally able to attack.
        describe("attacks with the ally whose damage was prevented", function()
            ---defended sits 0.5" from the enemy and hits for 10; other_ally is
            ---equally in range but hits for 2. The damage number alone says
            ---which model swung.
            local function setup_two_allies()
                make_unit("dr_defended", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "10/2", rng = 0 },
                })
                make_unit("dr_other", "player1", "TestUnit", {
                    position = { x = 1, y = 0, z = 0 },
                    stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "2/1", rng = 0 },
                })
                make_unit("dr_enemy2", "player2", "TestUnit", {
                    position = { x = 0.5, y = 0, z = 0 },
                    stats = { hp = 40, acc = 5, def = 3, spd = 5, pow = "2/1", rng = 0 },
                    health = 40,
                    max_health = 40,
                })
            end

            it("the defended ally is the one prompted and the one that attacks", function()
                setup_two_allies()
                Combat._die_override = 18

                local prompted = nil
                State._decision_auto_resolver = function(d)
                    if d.type == "divine_retribution" then
                        prompted = d.context.retaliator_id
                        return { attack = true }
                    end
                    return nil
                end

                Events.fire("on_damage_prevented", {
                    target_id = "dr_defended",
                    original_amount = 5,
                    source = "attack",
                    source_unit_id = "dr_enemy2",
                })

                assert.are.equal("dr_defended", prompted, "the card names the ally whose damage was prevented")
                assert.are.equal(
                    30,
                    State.units.dr_enemy2.health,
                    "10 damage = dr_defended's POW; 2 would mean dr_other swung instead"
                )
            end)

            it("ignores a retaliator_id in the choice — the card offers no ally pick", function()
                setup_two_allies()
                Combat._die_override = 18

                State._decision_auto_resolver = function(d)
                    if d.type == "divine_retribution" then
                        return { attack = true, retaliator_id = "dr_other" }
                    end
                    return nil
                end

                Events.fire("on_damage_prevented", {
                    target_id = "dr_defended",
                    original_amount = 5,
                    source = "attack",
                    source_unit_id = "dr_enemy2",
                })

                assert.are.equal(
                    30,
                    State.units.dr_enemy2.health,
                    "a stray retaliator_id must not redirect the attack to another ally"
                )
            end)

            it("does nothing when the defended ally cannot attack — never falls back to another ally", function()
                make_unit("dr_defended", "player1", "TestUnit", {
                    -- 20" away with no ranged capability: neither melee nor
                    -- ranged validates.
                    position = { x = 20, y = 0, z = 0 },
                    stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "10/2", rng = 0 },
                })
                make_unit("dr_other", "player1", "TestUnit", {
                    position = { x = 1, y = 0, z = 0 },
                    stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "2/1", rng = 0 },
                })
                make_unit("dr_enemy2", "player2", "TestUnit", {
                    position = { x = 0.5, y = 0, z = 0 },
                    stats = { hp = 40, acc = 5, def = 3, spd = 5, pow = "2/1", rng = 0 },
                    health = 40,
                    max_health = 40,
                })
                Combat._die_override = 18

                local decision_fired = false
                State._decision_auto_resolver = function(d)
                    if d.type == "divine_retribution" then
                        decision_fired = true
                        return { attack = true }
                    end
                    return nil
                end

                Events.fire("on_damage_prevented", {
                    target_id = "dr_defended",
                    original_amount = 5,
                    source = "attack",
                    source_unit_id = "dr_enemy2",
                })

                assert.is_false(decision_fired, "an ally that cannot attack must not open a prompt")
                assert.are.equal(40, State.units.dr_enemy2.health, "dr_other must not attack in dr_defended's place")
            end)
        end)

        -- =====================================================
        -- S24 Stage 8: G2 shape, seat routing and the clobber mitigation
        -- =====================================================
        -- on_damage_prevented fires BARE from combat.lua:444, one statement
        -- before apply_damage's on_complete runs the attack tail into
        -- Phases._prompt_action() -- which raises action_choose_action over
        -- this prompt through a plain set_pending_decision. Without
        -- rescue_on_clobber the reaction is dropped on the floor every single
        -- time; with it the entry goes back on the HEAD of the queue and
        -- resurfaces at the next free slot.
        describe("survives the attack tail (S24 Stage 8)", function()
            local function setup_prevented()
                make_unit("dr2_defended", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "10/2", rng = 0 },
                })
                make_unit("dr2_enemy", "player2", "TestUnit", {
                    position = { x = 0.5, y = 0, z = 0 },
                    stats = { hp = 40, acc = 5, def = 3, spd = 5, pow = "2/1", rng = 0 },
                    health = 40,
                    max_health = 40,
                })
                Events.fire("on_damage_prevented", {
                    target_id = "dr2_defended",
                    original_amount = 5,
                    source = "attack",
                    source_unit_id = "dr2_enemy",
                })
            end

            it("routes the prompt to the defending ally's seat", function()
                setup_prevented()
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("divine_retribution", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key)
                assert.are.equal("dr2_defended", State.pending_decision.context.retaliator_id)
                assert.are.equal(
                    "dr2_enemy",
                    State.pending_decision.context.target_id,
                    "context.target_id is the ENEMY the free attack is aimed at, not the defended ally"
                )
            end)

            it("is rescued rather than dropped when the attack tail re-prompts over it", function()
                setup_prevented()
                assert.are.equal("divine_retribution", State.pending_decision.type)

                -- Exactly what Phases._prompt_action() does at the end of the
                -- attacker's own attack tail.
                State.set_pending_decision({
                    type = "action_choose_action",
                    player_key = "player2",
                    context = {},
                    callback = function() end,
                })

                assert.are.equal("action_choose_action", State.pending_decision.type)
                assert.are.equal(1, #State._decision_queue, "the reaction must be rescued, not silently lost")
                assert.are.equal("divine_retribution", State._decision_queue[1].type)
            end)

            it("drops itself cleanly when the free attack stopped being legal while queued", function()
                setup_prevented()
                State.set_pending_decision({
                    type = "action_choose_action",
                    player_key = "player2",
                    context = {},
                    callback = function() end,
                })
                assert.are.equal(1, #State._decision_queue)

                -- The would-be victim leaves the table before the rescued entry
                -- is promoted; `revalidate` must drop it, not swing at a ghost.
                State.units["dr2_enemy"] = nil
                State.resolve_decision("end")

                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
            end)

            it("does not stay slotted when the prompt cannot be rendered", function()
                local raised = nil
                State._on_pending_decision = function(d)
                    if d.type == "divine_retribution" then
                        raised = d
                        error("simulated HUD render failure")
                    end
                end
                setup_prevented()
                State._on_pending_decision = nil

                assert.is_not_nil(raised, "the prompt must have been attempted")
                assert.is_function(raised.on_refused)
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
                assert.are.equal(40, State.units["dr2_enemy"].health, "no answer, no free attack")
            end)
        end)
    end)

    -- =========================================================
    -- 12. Dreadful Command
    -- =========================================================

    describe("Dreadful Command", function()
        before_each(function()
            Legacies.register("player1", "Dreadful Command")
        end)

        ---Real CARD_DB shape (G5): "Fallen" is an entry in `subtypes`;
        ---`faction` is one of exactly four values and is "Legion of the
        ---Fallen" for every Fallen-subtype card. A fixture with
        ---faction = "Fallen" is not a card this game can contain, and it made
        ---the substring bug invisible.
        local function install_fallen_fixture()
            CARD_DB = CARD_DB or {}
            CARD_DB["FallenAlly"] = {
                card_type = "unit",
                rank = "basic",
                faction = "Legion of the Fallen",
                subtypes = { "Fallen" },
                echo_cost = 2,
            }
            Spells.DEFINITIONS["Twin Flames"] = Spells.DEFINITIONS["Twin Flames"]
                or {
                    spell_type = "channel",
                    echo_cost = 2,
                    effect = "multi_damage",
                    damage = 2,
                    max_targets = 2,
                    target_filter = "enemies",
                }
        end

        local function fire_dc_damage_spell()
            Events.fire("on_spell_resolved", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
                targets = {},
                cancelled = false,
            })
        end

        -- S24 Stage 8: this decision type is now the ALLY PICK only. The
        -- action itself runs through the shared granted-action flow
        -- (Phases._prompt_granted_choice -> action_granted_choose), which is
        -- what gives the move its SPD clamp, rim/terrain validation,
        -- engagement free hit, on_move_resolved and standee sync. The old
        -- callback wrote `ally.position = choice.position` RAW and skipped
        -- every one of them.
        it("hands the picked Fallen ally to the granted-action flow", function()
            local saved_db = CARD_DB
            install_fallen_fixture()

            make_unit("u1", "player1", "TestUnit", { position = { x = 10, y = 0, z = 0 } })
            make_unit("fallen1", "player1", "FallenAlly", { position = { x = 0, y = 0, z = 0 } })
            setup_activation("u1")

            local pick_seen, granted_seen = nil, nil
            State._decision_auto_resolver = function(d)
                if d.type == "dreadful_command" then
                    pick_seen = d
                    return { card_name = "fallen1" }
                elseif d.type == "action_granted_choose" then
                    granted_seen = d
                    return { destination = { x = 3, y = 0, z = 0 } }
                end
                return nil
            end

            fire_dc_damage_spell()

            assert.is_not_nil(pick_seen, "the ally pick must be offered")
            assert.are.equal("player1", pick_seen.player_key)
            assert.are.same({ "fallen1" }, pick_seen.context.eligible)
            assert.are.same(
                { { label = "FallenAlly", name = "fallen1" } },
                pick_seen.context.entries,
                "card-pick entries carry the unit id in `name` so the panel resolves { card_name = <uid> }"
            )
            assert.is_not_nil(granted_seen, "the pick must hand off to the shared granted-action flow")
            assert.are.equal("fallen1", granted_seen.context.unit_id)
            assert.are.equal(3, State.units.fallen1.position.x, "the move runs through execute_granted_move")
            assert.is_true(State.current_activation._dreadful_command_used["fallen1"])

            CARD_DB = saved_db
        end)

        it("is once per ally per activation once the grant is actually used", function()
            local saved_db = CARD_DB
            install_fallen_fixture()

            make_unit("u1", "player1", "TestUnit", { position = { x = 10, y = 0, z = 0 } })
            make_unit("fallen1", "player1", "FallenAlly", { position = { x = 0, y = 0, z = 0 } })
            setup_activation("u1")

            local call_count = 0
            State._decision_auto_resolver = function(d)
                if d.type == "dreadful_command" then
                    call_count = call_count + 1
                    return { card_name = "fallen1" }
                elseif d.type == "action_granted_choose" then
                    return { destination = { x = 1, y = 0, z = 0 } }
                end
                return nil
            end

            fire_dc_damage_spell()
            -- Second spell, same activation: the only Fallen ally is spent.
            fire_dc_damage_spell()

            assert.are.equal(1, call_count)

            CARD_DB = saved_db
        end)

        -- The old code marked the ally used BEFORE the prompt and never gave
        -- it back, so declining burned the once-per-activation offer. The
        -- grant is handed back only when the granted action was skipped;
        -- once the shared machinery has CONSUMED it (execute_granted_*
        -- consumes on entry), it stays spent — same contract as Battle Cry.
        it("hands the once-per-activation grant back when the granted action is declined", function()
            local saved_db = CARD_DB
            install_fallen_fixture()

            make_unit("u1", "player1", "TestUnit", { position = { x = 10, y = 0, z = 0 } })
            make_unit("fallen1", "player1", "FallenAlly", { position = { x = 0, y = 0, z = 0 } })
            setup_activation("u1")

            local call_count = 0
            State._decision_auto_resolver = function(d)
                if d.type == "dreadful_command" then
                    call_count = call_count + 1
                    return { card_name = "fallen1" }
                end
                -- action_granted_choose declines.
                return nil
            end

            fire_dc_damage_spell()
            assert.is_nil(
                State.current_activation._dreadful_command_used["fallen1"],
                "a declined grant must not burn the offer"
            )

            fire_dc_damage_spell()
            assert.are.equal(2, call_count, "the ally is offered again on the next damage spell")

            CARD_DB = saved_db
        end)

        it("does not grant into an activation that ended while the prompt was up", function()
            local saved_db = CARD_DB
            install_fallen_fixture()

            make_unit("u1", "player1", "TestUnit", { position = { x = 10, y = 0, z = 0 } })
            make_unit("fallen1", "player1", "FallenAlly", { position = { x = 0, y = 0, z = 0 } })
            setup_activation("u1")

            local granted_seen = false
            State._decision_auto_resolver = function(d)
                if d.type == "dreadful_command" then
                    -- The active unit dies (or the activation simply ends)
                    -- between the prompt going up and the answer coming back.
                    State.current_activation = nil
                    return { card_name = "fallen1" }
                elseif d.type == "action_granted_choose" then
                    granted_seen = true
                end
                return nil
            end

            fire_dc_damage_spell()

            assert.is_false(granted_seen, "the grant must not land in a foreign (or absent) activation")
            assert.is_nil(State.pending_decision)

            CARD_DB = saved_db
        end)

        it("does not trigger for non-damage spells", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            -- Shape matches the real CARD_DB (G5): "Fallen" is an entry in
            -- `subtypes`; `faction` is one of exactly four values and is
            -- "Legion of the Fallen" for every Fallen-subtype card. A fixture
            -- with faction = "Fallen" is not a card this game can contain, and
            -- it made the substring bug invisible.
            CARD_DB["FallenAlly"] = {
                card_type = "unit",
                rank = "basic",
                faction = "Legion of the Fallen",
                subtypes = { "Fallen" },
                echo_cost = 2,
            }

            make_unit("fallen1", "player1", "FallenAlly")
            setup_activation("u1")

            -- Ensure Rites of Healing exists (heal spell)
            Spells.DEFINITIONS["Rites of Healing"] = Spells.DEFINITIONS["Rites of Healing"]
                or {
                    spell_type = "channel",
                    echo_cost = 4,
                    effect = "multi_heal",
                }

            local decision_fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "dreadful_command" then
                    decision_fired = true
                end
                return nil
            end

            Events.fire("on_spell_resolved", {
                player_key = "player1",
                card_name = "Rites of Healing",
                card_type = "channel",
                cancelled = false,
            })

            assert.is_false(decision_fired)

            CARD_DB = saved_db
        end)

        -- =====================================================
        -- Fallen is a SUBTYPE, not a faction (G5)
        -- =====================================================
        -- The decisive case is the NEGATIVE one: a card whose FACTION is
        -- "Legion of the Fallen" but whose `subtypes` do NOT include "Fallen".
        -- `string.find(card.faction, "Fallen")` matches the faction string, so
        -- the old gate swept in all 36 Legion cards instead of the 10 that
        -- carry the subtype. A spec that only exercises a genuine Fallen card
        -- is green both before and after the fix and proves nothing.
        --
        -- Both cards below are real CARD_DB entries, so the fixture cannot
        -- drift from the data the engine actually reads:
        --   Dead-at-Arms          faction "Legion of the Fallen", subtypes {"Fallen"}
        --   Disciple of Anush-Vah faction "Legion of the Fallen", subtypes {"Human"}
        describe("Fallen eligibility is by subtype, not by faction substring", function()
            local function fire_damage_spell()
                Spells.DEFINITIONS["Twin Flames"] = Spells.DEFINITIONS["Twin Flames"]
                    or {
                        spell_type = "channel",
                        echo_cost = 2,
                        effect = "multi_damage",
                        damage = 2,
                        max_targets = 2,
                        target_filter = "enemies",
                    }
                Events.fire("on_spell_resolved", {
                    player_key = "player1",
                    card_name = "Twin Flames",
                    card_type = "channel",
                    targets = {},
                    cancelled = false,
                })
            end

            it("a Legion-faction ally WITHOUT the Fallen subtype is not eligible", function()
                make_unit("legion_human", "player1", "Disciple of Anush-Vah", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = { hp = 8, acc = 1, def = 11, spd = 6, pow = "3/1", rng = 6 },
                })
                setup_activation("u1")

                local decision_fired = false
                State._decision_auto_resolver = function(d)
                    if d.type == "dreadful_command" then
                        decision_fired = true
                    end
                    return nil
                end

                fire_damage_spell()

                assert.is_false(
                    decision_fired,
                    'Disciple of Anush-Vah is subtypes {"Human"} — the faction substring must not select it'
                )
            end)

            it("a Legion-faction ally WITH the Fallen subtype is eligible", function()
                make_unit("real_fallen", "player1", "Dead-at-Arms", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = { hp = 10, acc = 2, def = 12, spd = 6, pow = "3/1", rng = 0 },
                })
                setup_activation("u1")

                local eligible = nil
                State._decision_auto_resolver = function(d)
                    if d.type == "dreadful_command" then
                        eligible = d.context.eligible
                    end
                    return nil
                end

                fire_damage_spell()

                assert.are.same({ "real_fallen" }, eligible)
            end)

            it("a non-Fallen ally is filtered OUT of a mixed eligible list", function()
                make_unit("real_fallen", "player1", "Dead-at-Arms", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = { hp = 10, acc = 2, def = 12, spd = 6, pow = "3/1", rng = 0 },
                })
                make_unit("legion_human", "player1", "Disciple of Anush-Vah", {
                    position = { x = 2, y = 0, z = 0 },
                    stats = { hp = 8, acc = 1, def = 11, spd = 6, pow = "3/1", rng = 6 },
                })
                setup_activation("u1")

                local eligible = nil
                State._decision_auto_resolver = function(d)
                    if d.type == "dreadful_command" then
                        eligible = d.context.eligible
                    end
                    return nil
                end

                fire_damage_spell()

                assert.are.same({ "real_fallen" }, eligible)
            end)
        end)
    end)

    -- =========================================================
    -- 13. Warding Insight
    -- =========================================================

    describe("Warding Insight", function()
        before_each(function()
            Legacies.register("player1", "Warding Insight")
        end)

        -- S24 Stage 8 remediation. The specs below this one fire
        -- on_spell_resolved DIRECTLY, which is the handler's SYNC fallback --
        -- they prove the handler works and nothing about whether a real cast
        -- can ever reach it.
        --
        -- It could not. Warding Insight's whole trigger set (_PREVENTION_EFFECTS)
        -- is swift-typed, and SpellsSwift MONKEY-PATCHES Spells.play_spell to
        -- divert every swift away from spells.lua's emitter. So converting the
        -- channel emitter to fire_async did nothing for this card -- its only
        -- reachable emitters are the two in spells_swift.lua, which were still
        -- bare. The prompt went up and the swift's own tail (hand -> discard ->
        -- callback) clobbered it one statement later.
        --
        -- This drives a REAL swift and asserts the ORDER: the prompt must still
        -- hold the slot after the cast returns, and the card must still be in
        -- HAND (the deferred tail has not run). Asserting merely that the prompt
        -- appeared cannot see the clobber.
        --
        -- 🔴 S32 STAGE D SHARPENED THE PREMISE, and the sharpening is the point.
        -- Every effect in `_PREVENTION_EFFECTS` -- counter_spell, reversion,
        -- prevent_damage, resonant_guard, floor_health, redirect_ranged,
        -- rush_absorb, price_of_devotion -- belongs to a REACTION-ONLY swift,
        -- and Spells.can_play_spell now refuses one outside its window. So the
        -- proactive emitter this test used to drive is no longer reachable by
        -- ANY card that can trigger Warding Insight, and `_play_reactive_swift`'s
        -- emitter is the only one left: this test is now the whole of the card's
        -- live coverage rather than half of it.
        it("survives the swift's own tail when a real prevention swift is cast", function()
            local caster = State.add_test_unit({ unit_id = "wi_caster", owner = "player1" })
            State.current_activation = { unit_id = caster, ap = 2, skill_usage = {} }
            local ally = State.add_test_unit({ unit_id = "wi_ally", owner = "player1", health = 10 })
            State.players.player1.hand = { "Ward of Valcaris" }
            State.players.player1.echo = 10
            State.players.player1.deck = { "TopCard", "OtherCard" }
            State.players.player1.discard = {}

            local raised = {}
            State._decision_auto_resolver = nil
            State._on_pending_decision = function(d)
                -- The window's own swift_reaction is the QUESTION being asked,
                -- not part of the ordering under test; what has to come first
                -- after it is the reaction, never the resuming flow.
                if d.type ~= "swift_reaction" then
                    table.insert(raised, d.type)
                end
            end

            -- The interrupted action, standing in for combat.lua's damage
            -- pipeline: it must not resume until the reaction has been answered.
            local resumed = 0
            SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
                target_id = ally,
                amount = 3,
                source = "attack",
            }, function()
                resumed = resumed + 1
            end)
            assert.are.equal("swift_reaction", State.pending_decision.type, "the window never offered the ward")
            State.resolve_decision({ card_name = "Ward of Valcaris" })

            assert.is_not_nil(State.pending_decision, "the swift tail clobbered the prompt")
            assert.are.equal("warding_insight", State.pending_decision.type)
            assert.are.equal("TopCard", State.pending_decision.context.card)
            -- S138 (owner ruling): the resolving swift is out of the hand while
            -- it resolves, so the tail's wait is read off the DISCARD (it used
            -- to be read off the hand still holding it).
            assert.are.equal(0, #State.players.player1.hand, "S138: out of the hand while it resolves")
            assert.are.equal(
                0,
                #State.players.player1.discard,
                "the swift's hand->discard tail must WAIT for the reaction"
            )
            assert.are.equal(0, resumed, "and the interrupted action must not resume either")

            State.resolve_decision({ place = "bottom" })

            assert.are.equal("OtherCard", State.players.player1.deck[1], "the peeked card went to the bottom")
            assert.are.equal(0, #State.players.player1.hand, "the deferred tail ran after the reaction")
            assert.are.equal(1, #State.players.player1.discard)
            assert.are.equal(0, #State._decision_queue, "no residue: queue")
            -- The interrupted action resuming afterwards is flow RESUMING, not
            -- residue -- and its ORDER is the real pin: before the fix the tail
            -- ran one statement after the prompt went up and took the slot.
            assert.are.equal("warding_insight", raised[1], "the reaction must be raised first")
            assert.are.equal(1, resumed, "the interrupted action resumes AFTER the reaction, exactly once")
            State._on_pending_decision = nil
        end)

        it("peeks top card after prevention spell resolves", function()
            State.players.player1.deck = { "TopCard", "OtherCard" }

            -- Ensure Neutralizing Ward definition exists
            Spells.DEFINITIONS["Neutralizing Ward"] = Spells.DEFINITIONS["Neutralizing Ward"]
                or {
                    spell_type = "swift",
                    echo_cost = 3,
                    effect = "counter_spell",
                }

            local peeked = nil
            State._decision_auto_resolver = function(d)
                if d.type == "warding_insight" then
                    peeked = d.context.card
                    return { place = "bottom" }
                end
                return nil
            end

            Events.fire("on_spell_resolved", {
                player_key = "player1",
                card_name = "Neutralizing Ward",
                card_type = "swift",
                cancelled = false,
            })

            assert.are.equal("TopCard", peeked)
            -- Card moved to bottom
            assert.are.equal("OtherCard", State.players.player1.deck[1])
            assert.are.equal("TopCard", State.players.player1.deck[2])
        end)

        it("does not trigger for non-prevention spells", function()
            State.players.player1.deck = { "TopCard" }

            Spells.DEFINITIONS["Twin Flames"] = Spells.DEFINITIONS["Twin Flames"]
                or {
                    spell_type = "channel",
                    echo_cost = 2,
                    effect = "multi_damage",
                }

            local decision_fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "warding_insight" then
                    decision_fired = true
                end
                return nil
            end

            Events.fire("on_spell_resolved", {
                player_key = "player1",
                card_name = "Twin Flames",
                card_type = "channel",
                cancelled = false,
            })

            assert.is_false(decision_fired)
        end)

        it("fires on_cards_peeked event", function()
            State.players.player1.deck = { "TopCard" }

            Spells.DEFINITIONS["Neutralizing Ward"] = Spells.DEFINITIONS["Neutralizing Ward"]
                or {
                    spell_type = "swift",
                    echo_cost = 3,
                    effect = "counter_spell",
                }

            local peek_event_fired = false
            Events.on("on_cards_peeked", function(data)
                peek_event_fired = true
                assert.are.equal("warding_insight", data.source)
                assert.are.equal("TopCard", data.cards[1])
            end, { source_id = "test_peek" })

            State._decision_auto_resolver = function()
                return { place = "top" }
            end

            Events.fire("on_spell_resolved", {
                player_key = "player1",
                card_name = "Neutralizing Ward",
                card_type = "swift",
                cancelled = false,
            })

            assert.is_true(peek_event_fired)
        end)

        -- =====================================================
        -- S24 Stage 8: the deferred peek (G2) and the same-card invariant
        -- =====================================================
        -- The peek AND the on_cards_peeked fire used to happen EAGERLY at
        -- handler-fire time, outside any deferred run(done) -- the staleness
        -- bug the Death's Whisper G2 rewrite fixed (legacies.lua:997-1003).
        -- It bites hardest here: Ark's Vision is on the SAME legacy card and
        -- its on_cards_peeked handler can DRAW the peeked card out of the
        -- deck, so the prompt named a card that was no longer there and
        -- `table.remove(deck, 1)` bottomed a DIFFERENT one.
        local function install_ward_def()
            Spells.DEFINITIONS["Neutralizing Ward"] = Spells.DEFINITIONS["Neutralizing Ward"]
                or {
                    spell_type = "swift",
                    echo_cost = 3,
                    effect = "counter_spell",
                }
        end

        local function fire_ward(cancelled)
            Events.fire("on_spell_resolved", {
                player_key = "player1",
                card_name = "Neutralizing Ward",
                card_type = "swift",
                cancelled = cancelled or false,
            })
        end

        it("shows and bottoms the SAME card when a sibling peek handler draws the top card", function()
            install_ward_def()
            State.players.player1.deck = { "StolenCard", "SecondCard", "ThirdCard" }
            State.players.player1.hand = {}

            -- Stand-in for Ark's Vision: takes the peeked card out of the deck
            -- from inside the on_cards_peeked fire.
            Events.on("on_cards_peeked", function(data)
                if data.source ~= "warding_insight" then
                    return
                end
                local deck = State.players[data.player_key].deck
                table.insert(State.players[data.player_key].hand, table.remove(deck, 1))
            end, { source_id = "test:peek_thief", priority = 1 })

            local shown = nil
            State._decision_auto_resolver = function(d)
                if d.type == "warding_insight" then
                    shown = d.context.card
                    return { place = "bottom" }
                end
                return nil
            end

            fire_ward()

            assert.are.equal("SecondCard", shown, "the prompt must name the card that is on top NOW")
            assert.are.same(
                { "ThirdCard", "SecondCard" },
                State.players.player1.deck,
                "the card the player was SHOWN is the card that went to the bottom"
            )
            assert.are.same({ "StolenCard" }, State.players.player1.hand)
        end)

        it("does nothing when the sibling handler emptied the deck", function()
            install_ward_def()
            State.players.player1.deck = { "OnlyCard" }
            State.players.player1.hand = {}

            Events.on("on_cards_peeked", function(data)
                if data.source ~= "warding_insight" then
                    return
                end
                table.insert(State.players[data.player_key].hand, table.remove(State.players[data.player_key].deck, 1))
            end, { source_id = "test:peek_thief", priority = 1 })

            local offered = false
            State._decision_auto_resolver = function(d)
                if d.type == "warding_insight" then
                    offered = true
                end
                return { place = "bottom" }
            end

            fire_ward()

            assert.is_false(offered, "there is nothing left to look at")
            assert.are.equal(0, #State.players.player1.deck)
        end)

        it("keeps the deck as it is when the top card changed while the prompt was up", function()
            install_ward_def()
            State.players.player1.deck = { "TopCard", "OtherCard", "Third" }

            fire_ward()

            assert.is_not_nil(State.pending_decision)
            assert.are.equal("warding_insight", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal("TopCard", State.pending_decision.context.card)

            -- Something else draws while the prompt is live.
            table.remove(State.players.player1.deck, 1)
            State.resolve_decision({ place = "bottom" })

            assert.are.same(
                { "OtherCard", "Third" },
                State.players.player1.deck,
                "bottoming a card the player was never shown is worse than doing nothing"
            )
        end)

        it("does not trigger for a cancelled spell", function()
            install_ward_def()
            State.players.player1.deck = { "TopCard" }
            local offered = false
            State._decision_auto_resolver = function(d)
                if d.type == "warding_insight" then
                    offered = true
                end
                return nil
            end

            fire_ward(true)

            assert.is_false(offered, "a countered prevention spell prevented nothing")
        end)

        it("does not stay slotted when the prompt cannot be rendered", function()
            install_ward_def()
            State.players.player1.deck = { "TopCard", "OtherCard" }
            local raised = nil
            State._on_pending_decision = function(d)
                if d.type == "warding_insight" then
                    raised = d
                    error("simulated HUD render failure")
                end
            end

            fire_ward()
            State._on_pending_decision = nil

            assert.is_not_nil(raised, "the prompt must have been attempted")
            assert.is_function(raised.on_refused)
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.are.same({ "TopCard", "OtherCard" }, State.players.player1.deck, "a lost prompt reorders nothing")
        end)

        it("is rescued rather than dropped when the spell tail re-prompts over it", function()
            install_ward_def()
            State.players.player1.deck = { "TopCard", "OtherCard" }

            fire_ward()
            assert.are.equal("warding_insight", State.pending_decision.type)

            -- Exactly what the spell tail's Phases._prompt_action() does.
            State.set_pending_decision({
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function() end,
            })

            assert.are.equal(1, #State._decision_queue, "the reaction must be rescued, not silently lost")
            assert.are.equal("warding_insight", State._decision_queue[1].type)
        end)
    end)

    -- =========================================================
    -- 14. Ark's Vision
    -- =========================================================

    describe("Ark's Vision", function()
        before_each(function()
            Legacies.register("player1", "Ark's Vision")
        end)

        it("draws spell when peeked card is a spell", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Magic Bolt"] = { card_type = "channel", echo_cost = 2 }

            State.players.player1.deck = { "Magic Bolt", "Other" }
            State.players.player1.hand = {}

            Events.fire("on_cards_peeked", {
                player_key = "player1",
                cards = { "Magic Bolt" },
                source = "deaths_whisper",
            })
            -- S135: the reveal is a choice ("you may reveal one of them"); reveal card 1.
            State.resolve_decision({ card_name = "1" })

            -- Spell should be drawn
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("Magic Bolt", State.players.player1.hand[1])
            -- Deck should be smaller
            assert.are.equal(1, #State.players.player1.deck)

            CARD_DB = saved_db
        end)

        it("gains 2 echo when peeked card is not a spell", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", echo_cost = 3 }

            State.players.player1.deck = { "Warrior", "Other" }
            State.players.player1.echo = 5

            Events.fire("on_cards_peeked", {
                player_key = "player1",
                cards = { "Warrior" },
                source = "warding_insight",
            })
            -- S135: the reveal is a choice ("you may reveal one of them"); reveal card 1.
            State.resolve_decision({ card_name = "1" })

            -- Echo should increase
            assert.are.equal(7, State.players.player1.echo)
            -- Card stays on top
            assert.are.equal("Warrior", State.players.player1.deck[1])

            CARD_DB = saved_db
        end)

        it("does not re-enter on its own peek events", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Spell1"] = { card_type = "channel", echo_cost = 1 }

            State.players.player1.deck = { "Spell1" }
            State.players.player1.hand = {}

            -- Should not infinite loop
            Events.fire("on_cards_peeked", {
                player_key = "player1",
                cards = { "Spell1" },
                source = "arks_vision",
            })
            -- S135: the reveal is a choice ("you may reveal one of them"); reveal card 1.
            State.resolve_decision({ card_name = "1" })

            assert.are.equal(1, #State.players.player1.hand)

            CARD_DB = saved_db
        end)
    end)

    -- =========================================================
    -- 15. Runefold Acquisition
    -- =========================================================

    describe("Runefold Acquisition", function()
        before_each(function()
            Legacies.register("player1", "Runefold Acquisition")
        end)

        it("marks activation as runefold available", function()
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")
            State._decision_auto_resolver = function()
                return nil
            end
            Events.fire("on_activation_start", { unit_id = "u1" })
            assert.is_true(State.current_activation._runefold_available)
        end)

        it("get_runefold_spells returns eligible discard spells", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Basic Spell"] = { card_type = "channel", echo_cost = 2, rank = "basic" }
            CARD_DB["Legendary Spell"] = { card_type = "channel", echo_cost = 2, rank = "legendary" }

            State.players.player1.discard = { "Basic Spell", "Legendary Spell" }
            State.players.player1.echo = 10
            setup_activation("u1")
            State.current_activation._runefold_available = true

            local spells = Legacies.get_runefold_spells("player1")
            -- Only basic should be eligible (cost 2 + 1 = 3, echo 10 >= 3)
            assert.are.equal(1, #spells)
            assert.are.equal("Basic Spell", spells[1])

            CARD_DB = saved_db
        end)

        it("play_runefold_spell deducts cost+1 and banishes", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Basic Spell"] = {
                card_type = "channel",
                echo_cost = 2,
                rank = "basic",
            }
            -- Need a Spells definition for the spell
            Spells.DEFINITIONS["Basic Spell"] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "single_damage",
                damage = 3,
                target_filter = "enemies",
            }

            make_unit("target", "player2", "TestUnit", { health = 20 })
            make_unit("caster", "player1", "TestUnit")
            State.players.player1.discard = { "Basic Spell" }
            State.players.player1.echo = 10
            setup_activation("caster")
            State.current_activation._runefold_available = true

            State._decision_auto_resolver = function()
                return nil
            end

            local result = Legacies.play_runefold_spell("player1", "Basic Spell", { "target" })
            assert.is_truthy(result.valid)
            -- Echo deducted: 10 - 3 (2+1) = 7
            assert.are.equal(7, State.players.player1.echo)
            -- Card should be in banish
            assert.are.equal(1, #State.players.player1.banish)
            assert.are.equal("Basic Spell", State.players.player1.banish[1])

            Spells.DEFINITIONS["Basic Spell"] = nil
            CARD_DB = saved_db
        end)
    end)

    -- =========================================================
    -- 16. Molech's Augury
    -- =========================================================

    describe("Molech's Augury", function()
        before_each(function()
            Legacies.register("player1", "Molech's Augury")
        end)

        it("draws spell when top card is spell after discard spell play", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["TopSpell"] = { card_type = "channel", echo_cost = 1 }

            State.players.player1.deck = { "TopSpell", "Other" }
            State.players.player1.hand = {}

            State._decision_auto_resolver = function()
                return nil
            end

            Events.fire("on_spell_played_from_discard", {
                player_key = "player1",
                card_name = "SomeSpell",
            })

            -- Top spell should be drawn
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("TopSpell", State.players.player1.hand[1])

            CARD_DB = saved_db
        end)

        it("offers top/discard choice when non-spell revealed", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", echo_cost = 3 }

            State.players.player1.deck = { "Warrior", "Other" }

            local decision_type = nil
            State._decision_auto_resolver = function(d)
                decision_type = d.type
                return { place = "discard" }
            end

            Events.fire("on_spell_played_from_discard", {
                player_key = "player1",
                card_name = "SomeSpell",
            })

            assert.are.equal("molechs_augury", decision_type)
            -- Warrior should be in discard
            assert.are.equal("Other", State.players.player1.deck[1])
            local found = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Warrior" then
                    found = true
                end
            end
            assert.is_true(found)

            CARD_DB = saved_db
        end)

        -- =====================================================
        -- REACHABILITY — the trigger is LIVE (S24 Stage 9)
        -- =====================================================
        -- The tests above and below fire on_spell_played_from_discard BY HAND,
        -- which proves the handler's BEHAVIOUR and nothing about how the state
        -- is produced (G8). Until S24 Stage 9 that was all there was: the only
        -- emitter of the event was Legacies.play_runefold_spell, which THEN had
        -- zero callers, so this legacy was correct, specced, UI-wired and
        -- completely dead.
        --
        -- ⚠️ THAT IS NO LONGER TRUE OF play_runefold_spell, and this comment
        -- claimed it was until S41: Runefold Acquisition was built in S28 Stage E
        -- and wired to the seat — lua/ui.lua's pick reaches
        -- `Phases._prompt_runefold_pick` (lua/phases.lua), which calls
        -- `Legacies.play_runefold_spell`. The event has TWO live emitters now.
        --
        -- The other thing that changed is that Spell Recall (Ring of Time, 2 AP,
        -- target_filter "discard_spell") now raises the trigger. Spell Recall
        -- is reachable from a seat today and IS literally a spell played from a
        -- discard pile — gated on the pile being the CASTER'S OWN, because
        -- Molech's Augury says "your discard pile" and Spell Recall says "any
        -- discard pile".
        --
        -- The three specs below drive the REAL resolver through
        -- APSkills.use_skill and assert the REACTION (State.pending_decision),
        -- not that the recall resolved.

        ---Put a Spell Recall bearer on the board and activate it, the way the
        ---seat flow does (register_unit_skills → begin_activation), so
        ---APSkills.use_skill runs its real gate rather than being bypassed.
        local function recall_caster(owner)
            local uid = State.add_test_unit({
                unit_id = "ma_recaller",
                owner = owner,
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            EffectRegistry.register_unit_skills(uid)
            State.activation_order = {
                last_player = (owner == "player1") and "player2" or "player1",
                player1_done = false,
                player2_done = false,
            }
            Actions.begin_activation(uid)
            return uid
        end

        it("is REACHABLE: a Spell Recall out of the owner's own discard raises the prompt", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            -- A NON-spell on top, so the legacy has a choice to raise. A spell
            -- on top is drawn silently and there is no prompt at all.
            CARD_DB["Warrior"] = { card_type = "unit", echo_cost = 3 }

            State.players.player1.deck = { "Warrior", "Other" }
            State.players.player1.discard = { "Twin Flames" }
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            local uid = recall_caster("player1")
            local recall_result
            APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1" }, function(r)
                recall_result = r
            end)

            -- Assert the REACTION, not the action.
            assert.is_not_nil(State.pending_decision, "the legacy's reaction must be live")
            assert.are.equal("molechs_augury", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal("Warrior", State.pending_decision.context.card)
            -- And the recall's own completion is still open: the skill hands
            -- control back to the UI driver only once the reaction resolves,
            -- otherwise the driver's re-prompt clobbers this very decision.
            assert.is_nil(recall_result, "the recall must wait for the reaction")

            CARD_DB = saved_db
        end)

        it("does NOT raise for a Spell Recall out of the OPPONENT's discard", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", echo_cost = 3 }

            State.players.player1.deck = { "Warrior", "Other" }
            State.players.player1.discard = {}
            State.players.player2.discard = { "Twin Flames" }
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            local uid = recall_caster("player1")
            local recall_result
            APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player2" }, function(r)
                recall_result = r
            end)

            assert.is_nil(State.pending_decision, "'your discard pile' is not the opponent's")
            assert.are.equal(2, #State.players.player1.deck, "and the deck was never peeked")
            -- The action really happened (otherwise this would pass for the
            -- wrong reason — a rejected recall raises nothing either), and it
            -- ran to completion rather than parking on a reaction.
            assert.is_truthy(recall_result and recall_result.valid, "the recall itself must have succeeded")
            assert.are.equal("Twin Flames", State.players.player2.banish[1])

            CARD_DB = saved_db
        end)

        it("has a live engine emitter reachable from a seat (the reachability pin)", function()
            local fires = {}
            Events.on("on_spell_played_from_discard", function(d)
                table.insert(fires, d)
            end, { source_id = "spec:ma_reachability_pin", priority = 9 })

            -- Empty deck: the handler finishes without a prompt, so this pin
            -- measures the TRIGGER alone.
            State.players.player1.deck = {}
            State.players.player1.discard = { "Twin Flames" }

            local uid = recall_caster("player1")
            APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1" }, function() end)

            assert.are.equal(1, #fires, "if this ever goes back to 0, the legacy is dead again")
            assert.are.equal("player1", fires[1].player_key)
            assert.are.equal("Twin Flames", fires[1].card_name)
        end)

        it("raises for the legacy's owner and advances its drain exactly once when refused", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", echo_cost = 3 }

            State.players.player1.deck = { "Warrior", "Other" }
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            local seen
            State._on_pending_decision = function(d)
                if d.type == "molechs_augury" then
                    seen = d
                    error("simulated HUD render failure")
                end
            end

            local payload = {
                player_key = "player1",
                card_name = "SomeSpell",
                continuations = {},
            }
            Events.fire("on_spell_played_from_discard", payload)
            local advanced = 0
            for _, run in ipairs(payload.continuations) do
                run(function()
                    advanced = advanced + 1
                end)
            end

            State._on_pending_decision = nil

            assert.is_not_nil(seen, "the prompt must have been attempted")
            assert.are.equal("player1", seen.player_key)
            assert.is_function(seen.on_refused)
            assert.are.equal(1, advanced, "on_refused must advance the drain exactly once")
            assert.is_nil(State.pending_decision)
            assert.are.equal(2, #State.players.player1.deck, "a refusal leaves the deck alone")

            CARD_DB = saved_db
        end)

        it("fires on_card_discarded so Cursed Resolve sees the discard", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Warrior"] = { card_type = "unit", echo_cost = 3 }

            State.players.player1.deck = { "Warrior", "Other" }
            State.players.player1.echo = 0
            Legacies.register("player1", "Cursed Resolve")

            State._decision_auto_resolver = function()
                return { place = "discard" }
            end

            Events.fire("on_spell_played_from_discard", { player_key = "player1", card_name = "SomeSpell" })

            assert.are.equal(2, State.players.player1.echo, "Cursed Resolve gains 2 echo per discard")

            CARD_DB = saved_db
        end)

        it("discards the card the player was actually shown, not a stale deck[1]", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["StolenCard"] = { card_type = "unit", echo_cost = 3 }
            CARD_DB["SecondCard"] = { card_type = "unit", echo_cost = 3 }

            State.players.player1.deck = { "StolenCard", "SecondCard", "Third" }
            State.players.player1.hand = {}

            -- Ark's Vision lives on the SAME legacy card and draws deck[1]
            -- synchronously inside the on_cards_peeked fire.
            Events.on("on_cards_peeked", function(d)
                if d.source == "molechs_augury" then
                    table.insert(State.players.player1.hand, table.remove(State.players.player1.deck, 1))
                end
            end, { source_id = "spec:arks_vision_stub", priority = 2 })

            local shown
            State._decision_auto_resolver = function(d)
                if d.type == "molechs_augury" then
                    shown = d.context.card
                    return { place = "discard" }
                end
                return nil
            end

            Events.fire("on_spell_played_from_discard", { player_key = "player1", card_name = "SomeSpell" })

            assert.are.equal("SecondCard", shown, "the prompt must name the card that is on top NOW")
            local found = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "SecondCard" then
                    found = true
                end
            end
            assert.is_true(found)
            assert.are.equal("Third", State.players.player1.deck[1])

            CARD_DB = saved_db
        end)
    end)

    -- =========================================================
    -- 17. Chaotic Impulse
    -- =========================================================
    --
    -- S24 Stage 8: the trigger event moved from `on_card_discarded` to
    -- `on_unit_defeated`. The old specs fired `on_card_discarded` by hand and
    -- so asserted the handler's behaviour while the event it hung off was
    -- simply the wrong one — Combat.process_defeat never fires
    -- on_card_discarded (combat.lua:981 is a bare table.insert), so the card's
    -- printed trigger ("whenever a DEFEATED unit enters your discard pile")
    -- could not fire once, while every unit card discarded FROM HAND fired it
    -- spuriously. Both directions are pinned below.

    describe("Chaotic Impulse", function()
        local saved_db

        ---Register a spell fixture as BOTH a CARD_DB row and a
        ---Spells.DEFINITIONS entry, with a real, observable effect (heal 5 on a
        ---chosen ally).
        ---
        ---Both halves are load-bearing. All 75 spells in the real pool have a
        ---DEFINITIONS entry, and Spells.get_echo_cost returns EARLY for a card
        ---that has none (spells.lua:548-551) — before the `_free_next_spell`
        ---discount — so a CARD_DB-only fixture prices this legacy's FREE cast at
        ---full echo and then reports it unaffordable. That is a fixture that
        ---does not match production (see also G5 / the nested-stats rule).
        ---
        ---A resolved heal is what makes "the spell entered play" assertable;
        ---"the card reached the discard pile" alone would not distinguish a cast
        ---from the discard fallback.
        ---@param name string
        ---@param spell_type string "channel"|"swift"
        local function define_spell(name, spell_type)
            CARD_DB[name] = { card_type = spell_type, echo_cost = 2 }
            Spells.DEFINITIONS[name] = {
                spell_type = spell_type,
                echo_cost = 2,
                effect = "heal",
                amount = 5,
                target_filter = "allies",
            }
        end

        before_each(function()
            Legacies.register("player1", "Chaotic Impulse")
            -- S125 (FAQ July 2026 EFFIGY OF CHAOS): "If a spell is revealed
            -- through Chaotic Impulse, do I still need to spend echo to play it?
            -- A: Yes." -- the seat pays the 2 the test spells cost.
            State.players.player1.echo = 10
            saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["DeadUnit"] = { card_type = "unit", echo_cost = 2 }
            CARD_DB["TopItem"] = { card_type = "attachment", echo_cost = 1 }
            define_spell("TopSpell", "channel")
        end)

        after_each(function()
            CARD_DB = saved_db
            State._on_pending_decision = nil
        end)

        ---Fire the real defeat payload shape (combat.lua:1070-1078).
        ---@param opts table|nil
        ---@return table payload
        local function fire_defeat(opts)
            opts = opts or {}
            local payload = {
                unit_id = opts.unit_id or "dead1",
                killer_id = opts.killer_id,
                killer_owner = opts.killer_owner,
                owner = opts.owner or "player1",
                card_name = opts.card_name or "DeadUnit",
                banished = opts.banished,
                continuations = opts.continuations,
            }
            Events.fire("on_unit_defeated", payload)
            return payload
        end

        ---@param discard table
        ---@param name string
        ---@return boolean
        local function contains(discard, name)
            for _, c in ipairs(discard) do
                if c == name then
                    return true
                end
            end
            return false
        end

        it("discards a revealed non-spell when one of your units is defeated", function()
            State.players.player1.deck = { "TopItem", "Other" }

            State._decision_auto_resolver = function()
                return nil
            end

            fire_defeat()

            assert.is_true(contains(State.players.player1.discard, "TopItem"))
            assert.are.equal("Other", State.players.player1.deck[1])
        end)

        it("offers to play the revealed card when it is a spell", function()
            State.players.player1.deck = { "TopSpell", "Other" }
            State.players.player1.hand = {}
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")

            local offered, seat = nil, nil
            State._decision_auto_resolver = function(d)
                if d.type == "chaotic_impulse" then
                    offered = d.context.card
                    seat = d.player_key
                    return { play = false } -- decline
                end
                return nil
            end

            fire_defeat()

            assert.are.equal("TopSpell", offered)
            assert.are.equal("player1", seat, "the prompt belongs to the legacy's owner")
            -- S126 (owner ruling 2026-11-15): a revealed spell that is not played
            -- STAYS ON TOP of the deck -- declining no longer discards it.
            assert.is_false(contains(State.players.player1.discard, "TopSpell"))
            assert.are.equal("TopSpell", State.players.player1.deck[1])
        end)

        -- =====================================================
        -- WRONG-TRIGGER REGRESSION PINS (the point of this rewrite)
        -- =====================================================

        it("does NOT fire when a unit card is discarded from hand", function()
            -- The printed trigger is a DEFEAT. Phases._discard_from_hand fires
            -- on_card_discarded, which the handler used to listen on — every
            -- hand-discarded unit card wrongly triggered the reveal.
            State.players.player1.deck = { "TopItem" }

            local fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "chaotic_impulse" then
                    fired = true
                end
                return nil
            end

            Events.fire("on_card_discarded", {
                player_key = "player1",
                card_name = "DeadUnit",
                source = "discard_from_hand",
            })

            assert.is_false(fired)
            assert.are.equal(1, #State.players.player1.deck, "nothing may leave the deck on a hand discard")
        end)

        it("fires off the real defeat payload, which never carries player_key", function()
            -- The old gate read data.player_key; on_unit_defeated has no such
            -- field (it carries `owner`), so a copy-paste of the old gate onto
            -- the new event would silently never match.
            State.players.player1.deck = { "TopItem" }

            State._decision_auto_resolver = function()
                return nil
            end

            local payload = fire_defeat()
            assert.is_nil(payload.player_key)
            assert.is_true(contains(State.players.player1.discard, "TopItem"))
        end)

        it("ignores a defeated unit belonging to the other player", function()
            State.players.player1.deck = { "TopItem" }

            fire_defeat({ owner = "player2" })

            assert.are.equal(1, #State.players.player1.deck)
        end)

        it("ignores a BANISHED unit — its card never enters the discard pile", function()
            State.players.player1.deck = { "TopItem" }

            fire_defeat({ banished = true })

            assert.are.equal(1, #State.players.player1.deck)
        end)

        it("ignores a defeated Seeker — its card goes to the seeker zone", function()
            CARD_DB["DeadSeeker"] = { card_type = "seeker", echo_cost = 0 }
            State.players.player1.deck = { "TopItem" }

            fire_defeat({ card_name = "DeadSeeker" })

            assert.are.equal(1, #State.players.player1.deck)
        end)

        it("respects ResolutionStack.MAX_DEPTH", function()
            for i = 1, ResolutionStack.MAX_DEPTH do
                ResolutionStack.push({ type = "legacy", source_id = "test" .. i })
            end

            State.players.player1.deck = { "TopCard" }

            State._decision_auto_resolver = function()
                return nil
            end

            fire_defeat()

            assert.are.equal(1, #State.players.player1.deck)

            ResolutionStack.reset()
        end)

        -- =====================================================
        -- Chain-key leak on refusal
        -- =====================================================

        it("releases the chain key when the prompt cannot be rendered, and advances exactly once", function()
            -- Pre-fix: _chain_sources was set before the raise and cleared ONLY
            -- inside the callback. With no UI branch the decision was refused,
            -- the callback never ran, and the key stayed set for the rest of
            -- the game — permanently disabling this legacy for that player.
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            State.players.player1.deck = { "TopSpell", "Other" }
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")

            State._on_pending_decision = function(d)
                if d.type == "chaotic_impulse" then
                    error("simulated HUD render failure")
                end
            end

            local payload = fire_defeat({ continuations = {} })
            local advanced = 0
            for _, run in ipairs(payload.continuations) do
                run(function()
                    advanced = advanced + 1
                end)
            end

            assert.are.equal(1, advanced, "on_refused must advance the defeat drain exactly once")
            assert.is_nil(
                Legacies._chain_sources["chaotic_impulse:player1"],
                "the chain key must be released on refusal or the legacy is dead for the rest of the game"
            )
            assert.is_nil(State.pending_decision)

            -- And it really is usable again.
            State._on_pending_decision = nil
            State._decision_auto_resolver = function()
                return { play = false }
            end
            State.players.player1.deck = { "TopItem" }
            fire_defeat({ unit_id = "dead2" })
            assert.is_true(contains(State.players.player1.discard, "TopItem"))
        end)

        it("suspends the defeat drain on the prompt and advances once when answered", function()
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            State.players.player1.deck = { "TopSpell", "Other" }
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")

            local payload = fire_defeat({ continuations = {} })
            local advanced = 0
            for _, run in ipairs(payload.continuations) do
                run(function()
                    advanced = advanced + 1
                end)
            end

            assert.are.equal(0, advanced, "the drain must wait for the answer")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("chaotic_impulse", State.pending_decision.type)

            State.resolve_decision({ play = false })

            assert.are.equal(1, advanced)
            assert.is_nil(Legacies._chain_sources["chaotic_impulse:player1"])
        end)

        -- =====================================================
        -- No activation → no half-draw
        -- =====================================================

        it("discards instead of offering the play when there is no activation", function()
            -- Pre-fix the play branch pulled the card out of the deck and into
            -- hand, then did nothing at all when current_activation was nil —
            -- a free draw plus a lost card effect.
            State.current_activation = nil
            State.players.player1.deck = { "TopSpell", "Other" }
            State.players.player1.hand = {}

            local fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "chaotic_impulse" then
                    fired = true
                end
                return nil
            end

            fire_defeat()

            assert.is_false(fired, "there is nowhere to play it from, so do not offer")
            assert.are.equal(0, #State.players.player1.hand, "the card must not be drawn")
            -- S126 (owner ruling 2026-11-15): a revealed spell that is not played
            -- STAYS ON TOP of the deck.
            assert.is_false(contains(State.players.player1.discard, "TopSpell"))
            assert.are.equal("TopSpell", State.players.player1.deck[1])
        end)

        -- =====================================================
        -- Top-card staleness (Ark's Vision runs inside on_cards_peeked)
        -- =====================================================

        it("offers the card on top AFTER the peek chain, not a stale deck[1]", function()
            -- A sibling on_cards_peeked handler (Ark's Vision) can DRAW deck[1]
            -- synchronously inside the fire. The old code captured the card
            -- before that, showed it, and then blind-removed deck[1] — so the
            -- player could be offered one card and lose a different one. The
            -- revealed card must be a SPELL here: that is the branch that
            -- actually prompts, and the prompt is where the mismatch shows.
            State.players.player1.deck = { "StolenSpell", "SecondSpell", "Third" }
            State.players.player1.hand = {}
            define_spell("StolenSpell", "channel")
            define_spell("SecondSpell", "channel")
            make_unit("u1", "player1", "TestUnit")
            setup_activation("u1")

            Events.on("on_cards_peeked", function(d)
                if d.source == "chaotic_impulse" then
                    local drawn = table.remove(State.players.player1.deck, 1)
                    table.insert(State.players.player1.hand, drawn)
                end
            end, { source_id = "spec:arks_vision_stub", priority = 2 })

            local offered
            State._decision_auto_resolver = function(d)
                if d.type == "chaotic_impulse" then
                    offered = d.context.card
                    return { play = false }
                end
                return nil
            end

            fire_defeat()

            assert.are.equal("StolenSpell", State.players.player1.hand[1], "the sibling handler took the peeked card")
            assert.are.equal("SecondSpell", offered, "the prompt must name the card that is on top NOW")
            -- S126 (owner ruling 2026-11-15): a revealed spell that is not played
            -- STAYS ON TOP of the deck -- the declined
            -- card that is on top NOW stays there; the stolen one is untouched.
            assert.are.equal(
                "SecondSpell",
                State.players.player1.deck[1],
                "the card actually on top after the peek chain is the one that stays on top"
            )
            assert.is_false(contains(State.players.player1.discard, "SecondSpell"))
            assert.is_false(contains(State.players.player1.discard, "StolenSpell"))
        end)

        -- =====================================================
        -- The Play branch — assert the CAST, not the prompt
        -- =====================================================
        --
        -- Every pre-existing test above answers `{ play = false }`, so nothing
        -- covered what the Play button actually did. Measured: it pulled the
        -- card into hand, Spells.play_spell rejected it, and the card was put
        -- back on top of the deck — a button that accepts a click and does
        -- nothing. See the blocker test below for why, and for the case split.

        ---Answer chaotic_impulse with Play, then aim the spell at `target_id`.
        local function play_it_at(target_id)
            State._decision_auto_resolver = function(d)
                if d.type == "chaotic_impulse" then
                    return { play = true }
                end
                if d.type == "action_select_spell_target" then
                    return { target_id = target_id }
                end
                return nil
            end
        end

        it("the Play branch actually casts the revealed spell — and it resolves", function()
            define_spell("TopSpell", "channel")
            State.players.player1.deck = { "TopSpell", "Other" }
            State.players.player1.hand = {}
            State.players.player1.echo = 2
            make_unit("u1", "player1", "TestUnit", { health = 5 })
            setup_activation("u1")

            play_it_at("u1")
            fire_defeat()

            assert.are.equal(10, State.units.u1.health, "the spell RESOLVED — 5 HP means the cast never happened")
            assert.is_true(contains(State.players.player1.discard, "TopSpell"), "and ended up in the discard pile")
            assert.are.equal("Other", State.players.player1.deck[1], "it left the deck")
            assert.are.equal(0, #State.players.player1.hand, "and did not get stranded in hand")
            -- S125 (FAQ July 2026 EFFIGY OF CHAOS): "do I still need to spend
            -- echo to play it? A: Yes." -- it is NOT a free cast (was: 0 spent).
            assert.are.equal(0, State.players.player1.echo, "the 2 echo was spent")
            assert.is_true(State.current_activation.spell_played)
            assert.is_nil(State.pending_decision)
            assert.is_nil(Legacies._chain_sources["chaotic_impulse:player1"])
        end)

        it("the free cast does not consume the activation's own channel slot", function()
            -- game_rules.md:317 — "Some abilities allow playing a Channel
            -- outside normal restrictions. These do NOT count toward the
            -- one-per-activation limit." So a player who has already played
            -- their channel can still take this one, and still has none left
            -- afterwards, i.e. the flag is restored rather than blanket-cleared.
            define_spell("TopSpell", "channel")
            State.players.player1.deck = { "TopSpell", "Other" }
            State.players.player1.hand = {}
            make_unit("u1", "player1", "TestUnit", { health = 5 })
            setup_activation("u1")
            State.current_activation.channel_played = true

            play_it_at("u1")
            fire_defeat()

            assert.are.equal(10, State.units.u1.health, "an already-spent channel slot must not block the free cast")
            assert.is_true(State.current_activation.channel_played, "and the slot stays spent afterwards")
        end)

        -- =====================================================
        -- NAMED BLOCKER: a channel during the opponent's activation
        -- =====================================================
        --
        -- game_rules.md:313 — a Channel "CANNOT be played ... during an
        -- opponent's activation", and Spells.can_play_spell enforces exactly
        -- that (spells.lua:664-670, "not your unit's activation"). Chaotic
        -- Impulse's trigger is one of YOUR units being defeated, which in the
        -- dominant case happens on the OPPONENT's turn — so for the 49 channels
        -- in the 75-spell pool the Play branch could not work at all.
        --
        -- The engine has no general "extra channel outside normal
        -- restrictions" grant (only per-card `def.quicken`), so this is a rules
        -- blocker, not an engine one, and lifting it is a ruling for the user
        -- plus a change in spells.lua. What the handler owes in the meantime is
        -- not to offer a choice it cannot honour: the card's own fallback
        -- ("otherwise, discard it") resolves instead, and the card never leaves
        -- the deck for a cast that will be refused.
        -- 🔴 S125: THE BLOCKER IS RULED BY THE OFFICIAL FAQ (July 2026, EFFIGY OF
        -- CHAOS): "Q: Can I play channel spells through Chaotic Impulse even
        -- during my opponents' activation? A: Yes." The example below is
        -- flipped: the channel is offered, cast and PAID (the extra-channel
        -- grant, Spells.extra_channel_holds).
        it("DOES offer -- and casts, at its price -- a CHANNEL during the opponent's activation", function()
            define_spell("TopSpell", "channel")
            State.players.player1.deck = { "TopSpell", "Other" }
            State.players.player1.hand = {}
            make_unit("e1", "player2", "TestUnit")
            make_unit("a1", "player1", "TestUnit", { health = 5 })
            setup_activation("e1")

            local offered = false
            State._decision_auto_resolver = function(d)
                if d.type == "chaotic_impulse" then
                    offered = true
                    return { play = true }
                end
                if d.type == "action_select_spell_target" then
                    return { target_id = "a1" }
                end
                return nil
            end

            fire_defeat()

            assert.is_true(offered, "FAQ: channels through Chaotic Impulse even during the opponent's activation")
            assert.is_true(contains(State.players.player1.discard, "TopSpell"), "cast, then to the discard")
            assert.are.equal("Other", State.players.player1.deck[1])
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(10, State.units.a1.health, "the channel resolved")
            assert.are.equal(10 - 2, State.players.player1.echo, "and its echo was spent (FAQ)")
            assert.is_nil(Legacies._chain_sources["chaotic_impulse:player1"])
        end)

        it("DOES offer — and casts — a SWIFT during the opponent's activation", function()
            -- game_rules.md:317-319 — a Swift can be played "at any time during
            -- the Action phase, including during an opponent's activation". The
            -- blocker above is specific to channels; this half of the branch
            -- must stay live, or the fix would have silenced the effect
            -- entirely.
            define_spell("TopSwift", "swift")
            State.players.player1.deck = { "TopSwift", "Other" }
            State.players.player1.hand = {}
            make_unit("e1", "player2", "TestUnit")
            make_unit("a1", "player1", "TestUnit", { health = 5 })
            setup_activation("e1")

            play_it_at("a1")
            fire_defeat()

            assert.are.equal(10, State.units.a1.health, "the swift resolved during the opponent's activation")
            assert.is_true(contains(State.players.player1.discard, "TopSwift"))
            assert.are.equal("Other", State.players.player1.deck[1])
            assert.are.equal(0, #State.players.player1.hand)
        end)

        it("re-checks castability when the top card changes while the prompt is queued", function()
            -- The entry can sit in the queue behind another prompt, and the top
            -- card can change underneath it. revalidate re-points at the new top
            -- — and must apply the same castability gate to it, or the Play
            -- button comes back for a card that cannot be cast.
            State._decision_auto_resolver = nil
            State.players.player1.deck = { "TopSpell", "SwapIn", "Other" }
            State.players.player1.hand = {}
            define_spell("TopSpell", "swift")
            define_spell("SwapIn", "channel")
            -- S125: a channel on the opponent's turn IS castable now (FAQ), so the
            -- swapped-in card is made unaffordable to keep the gate re-check.
            CARD_DB["SwapIn"].echo_cost = 50
            Spells.DEFINITIONS["SwapIn"].echo_cost = 50
            make_unit("e1", "player2", "TestUnit")
            setup_activation("e1")
            State.set_pending_decision({ type = "zz_incumbent", callback = function() end })

            fire_defeat()
            assert.are.equal("chaotic_impulse", State._decision_queue[1].type, "queued behind the incumbent")

            -- The swift on top is drawn away; a channel takes its place.
            table.remove(State.players.player1.deck, 1)
            State.resolve_decision(nil)

            assert.is_nil(State.pending_decision, "an unaffordable card must not resurface the Play button")
            -- S126 (owner ruling 2026-11-15): a revealed spell that is not played
            -- STAYS ON TOP of the deck.
            assert.is_false(contains(State.players.player1.discard, "SwapIn"))
            assert.are.equal("SwapIn", State.players.player1.deck[1], "the unplayable spell stays on top instead")
            assert.is_nil(Legacies._chain_sources["chaotic_impulse:player1"])
        end)
    end)

    -- =========================================================
    -- 18. Soul Tethering
    -- =========================================================
    --
    -- S24 Stage 8: the single composite decision (which demanded card_name AND
    -- ally_id AND skill_name back from one resolve, and which no UI helper can
    -- produce) is now three chained decisions — `soul_tethering`,
    -- `soul_tethering_ally`, `soul_tethering_skill`.
    --
    -- THE PIN THAT MATTERS is the chain-back, not the prompt. This handler
    -- raises from on_activation_start, and Phases._action_activate skips its
    -- own action_choose_action prompt whenever a pending_decision is left on
    -- screen (phases.lua:367) — so the raiser owes Phases._prompt_action()
    -- exactly one call when it finishes. Pre-fix there was none, and no
    -- on_refused either; the freeze was masked ONLY because the decision could
    -- never render. A spec that asserts "the prompt appeared" would miss it
    -- completely, so every test below counts the chain-back.

    describe("Soul Tethering", function()
        local saved_prompt_action
        local prompt_count

        before_each(function()
            Legacies.register("player1", "Soul Tethering")
            prompt_count = 0
            saved_prompt_action = Phases._prompt_action
            -- Stubbed both to COUNT the chain-back and to stop the real
            -- action_choose_action prompt from being auto-resolved by the
            -- decision resolver these tests install.
            Phases._prompt_action = function()
                prompt_count = prompt_count + 1
            end
        end)

        after_each(function()
            Phases._prompt_action = saved_prompt_action
            State._on_pending_decision = nil
        end)

        ---The two Fallen fixtures used across the flow tests. Real CARD_DB
        ---shape (G5): "Fallen" lives in `subtypes`; the faction is "Legion of
        ---the Fallen".
        ---@return function restore
        local function stock_card_db()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Fallen Grunt"] = {
                card_type = "unit",
                rank = "basic",
                faction = "Legion of the Fallen",
                subtypes = { "Fallen" },
                echo_cost = 2,
                skills = { { name = "Power", level = 2 }, { name = "Speed", level = 1 } },
            }
            CARD_DB["Fallen Target"] = {
                card_type = "unit",
                rank = "basic",
                faction = "Legion of the Fallen",
                subtypes = { "Fallen" },
                echo_cost = 2,
                skills = {},
            }
            return function()
                CARD_DB = saved_db
            end
        end

        ---Hand + battlefield + a live activation, ready to trigger.
        local function stage()
            State.players.player1.hand = { "Fallen Grunt" }
            make_unit("ally1", "player1", "Fallen Target", { position = { x = 0, y = 0, z = 0 } })
            make_unit("activator", "player1", "TestUnit")
            setup_activation("activator")
        end

        it("chains card -> ally -> skill and copies the ability onto the ally", function()
            local restore_db = stock_card_db()
            stage()
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            Events.fire("on_activation_start", { unit_id = "activator" })

            assert.is_not_nil(State.pending_decision, "step 1 must be raised")
            assert.are.equal("soul_tethering", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.same({ "Fallen Grunt" }, State.pending_decision.context.discardable)
            assert.are.same(
                { { label = "Fallen Grunt", name = "Fallen Grunt" } },
                State.pending_decision.context.entries,
                "the shared card-pick panel needs ready-made { label, name } entries"
            )
            assert.are.equal(0, prompt_count, "the activation prompt must not fire mid-chain")

            State.resolve_decision({ card_name = "Fallen Grunt" })

            assert.are.equal("soul_tethering_ally", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.same({ "ally1" }, State.pending_decision.context.allies)
            assert.are.same(
                { { label = "Fallen Target", name = "ally1" } },
                State.pending_decision.context.entries,
                "unit ids ride in `name`, the readable card name in `label`"
            )
            assert.are.equal(0, prompt_count)

            State.resolve_decision({ card_name = "ally1" })

            assert.are.equal("soul_tethering_skill", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.same({ "Power", "Speed" }, State.pending_decision.context.skills)
            assert.are.equal(0, prompt_count)

            State.resolve_decision({ skill_name = "Power" })

            assert.is_truthy(EffectRegistry.has_skill("ally1", "Power"))
            assert.are.equal(2, EffectRegistry.has_skill("ally1", "Power"), "the copied level travels with the skill")
            assert.are.equal(0, #State.players.player1.hand, "the chosen card is discarded")
            assert.is_true(State.current_activation._soul_tethering_used)
            assert.are.equal(1, prompt_count, "the activation must be resumed exactly once")

            restore_db()
        end)

        it("deregisters the copied skill at activation end, not just strips unit.skills", function()
            -- Pre-fix the cleanup closure only edited unit.skills; the
            -- EffectRegistry entry stayed live for the rest of the game, so
            -- EffectRegistry.has_skill kept answering true.
            local restore_db = stock_card_db()
            stage()
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            Events.fire("on_activation_start", { unit_id = "activator" })
            State.resolve_decision({ card_name = "Fallen Grunt" })
            State.resolve_decision({ card_name = "ally1" })
            State.resolve_decision({ skill_name = "Power" })
            assert.is_truthy(EffectRegistry.has_skill("ally1", "Power"))

            Events.fire("on_activation_end", { unit_id = "activator" })

            assert.is_false(
                EffectRegistry.has_skill("ally1", "Power"),
                "the temp effect must leave the EffectRegistry, not only unit.skills"
            )

            restore_db()
        end)

        -- A8 (A4 review). Both halves of the defect the registry's
        -- grant_skill/ungrant_skill pair exists to kill lived here: the grant
        -- was a raw `table.insert` into `ally.skills` carrying no provenance,
        -- and the activation-end cleanup stripped by NAME, FIRST MATCH. On an
        -- ally that already PRINTS the copied skill, "first match" is the native
        -- entry — so the cleanup destroyed the printed skill and left the
        -- temporary copy standing in its place. Permanently: `unit.skills` is
        -- serialized and `EffectRegistry._effects` is not, so the survivor comes
        -- back from a reload re-registered as if it were native (registry.lua's
        -- register_unit_skills). Copied level higher = permanent buff, lower =
        -- permanent nerf.
        it("leaves the ally's printed skill intact when the copy shares its name", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Fallen Donor"] = {
                card_type = "unit",
                rank = "basic",
                faction = "Legion of the Fallen",
                subtypes = { "Fallen" },
                echo_cost = 2,
                skills = { { name = "Defense", level = 3 } },
            }
            CARD_DB["Fallen Warden"] = {
                card_type = "unit",
                rank = "basic",
                faction = "Legion of the Fallen",
                subtypes = { "Fallen" },
                echo_cost = 2,
                skills = { { name = "Defense", level = 1 } },
            }

            State.players.player1.hand = { "Fallen Donor" }
            make_unit("ally1", "player1", "Fallen Warden", { skills = { { name = "Defense", level = 1 } } })
            -- The production path for a printed skill, so the native effect is
            -- registered under "<uid>:<name>" with source_type "skill" — the
            -- shape ungrant_skill must refuse to touch.
            EffectRegistry.register_unit_skills("ally1")
            make_unit("activator", "player1", "TestUnit")
            setup_activation("activator")
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            Events.fire("on_activation_start", { unit_id = "activator" })
            State.resolve_decision({ card_name = "Fallen Donor" })
            State.resolve_decision({ card_name = "ally1" })
            State.resolve_decision({ skill_name = "Defense" })

            local function defense_entries()
                local out = {}
                for _, s in ipairs(State.units.ally1.skills) do
                    if type(s) == "table" and s.name == "Defense" then
                        table.insert(out, s)
                    end
                end
                return out
            end

            local live = defense_entries()
            assert.are.equal(2, #live, "the copy is its own entry, never an overwrite of the printed skill")

            Events.fire("on_activation_end", { unit_id = "activator" })

            local left = defense_entries()
            assert.are.equal(1, #left, "exactly one Defense survives the cleanup")
            assert.are.equal(1, left[1].level, "and it is the PRINTED level 1, not the copied 3")
            assert.is_nil(left[1].granted_by, "a native entry carries no granted_by -- the copy was the one removed")

            -- Permanence check: unit.skills is what a save/load rebuilds from.
            local snapshot = State.serialize()
            EffectRegistry.reset()
            State.deserialize(snapshot)
            EffectRegistry.rehydrate_after_load()
            assert.are.equal(1, EffectRegistry.has_skill("ally1", "Defense"), "and it survives a reload as level 1")

            CARD_DB = saved_db
        end)

        -- =====================================================
        -- THE FREEZE PINS — one per step, plus the decline path
        -- =====================================================

        ---Fire the trigger with a hook that refuses (throws on render for) the
        ---named decision type, resolving every earlier step normally.
        ---@param refuse_type string
        ---@param answers table type -> choice
        local function drive_until_refusal(refuse_type, answers)
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            State._on_pending_decision = function(d)
                if d.type == refuse_type then
                    error("simulated HUD render failure")
                end
            end
            Events.fire("on_activation_start", { unit_id = "activator" })
            while State.pending_decision and answers[State.pending_decision.type] do
                State.resolve_decision(answers[State.pending_decision.type])
            end
        end

        it("resumes the activation exactly once when step 1 cannot be rendered", function()
            local restore_db = stock_card_db()
            stage()

            drive_until_refusal("soul_tethering", {})

            assert.is_nil(State.pending_decision, "an unrenderable prompt must not stay slotted")
            assert.are.equal(1, prompt_count, "without this the player's turn dies on activation")
            assert.is_nil(State.current_activation._soul_tethering_used, "nothing was spent")

            restore_db()
        end)

        it("resumes the activation exactly once when step 2 cannot be rendered", function()
            local restore_db = stock_card_db()
            stage()

            drive_until_refusal("soul_tethering_ally", { soul_tethering = { card_name = "Fallen Grunt" } })

            assert.is_nil(State.pending_decision)
            assert.are.equal(1, prompt_count)
            assert.are.equal(1, #State.players.player1.hand, "the card is only discarded at the commit step")

            restore_db()
        end)

        it("resumes the activation exactly once when step 3 cannot be rendered", function()
            local restore_db = stock_card_db()
            stage()

            drive_until_refusal("soul_tethering_skill", {
                soul_tethering = { card_name = "Fallen Grunt" },
                soul_tethering_ally = { card_name = "ally1" },
            })

            assert.is_nil(State.pending_decision)
            assert.are.equal(1, prompt_count)
            assert.are.equal(1, #State.players.player1.hand)
            assert.is_false(EffectRegistry.has_skill("ally1", "Power"))

            restore_db()
        end)

        it("resumes the activation exactly once on a decline at each step", function()
            local restore_db = stock_card_db()

            for _, step in ipairs({
                { answers = {}, decline_at = "soul_tethering" },
                { answers = { soul_tethering = { card_name = "Fallen Grunt" } }, decline_at = "soul_tethering_ally" },
                {
                    answers = {
                        soul_tethering = { card_name = "Fallen Grunt" },
                        soul_tethering_ally = { card_name = "ally1" },
                    },
                    decline_at = "soul_tethering_skill",
                },
            }) do
                State.init()
                State.current_phase = "action"
                Events.reset()
                EffectRegistry.reset()
                Legacies.register("player1", "Soul Tethering")
                prompt_count = 0
                stage()
                State._decision_auto_resolver = nil
                State.pending_decision = nil

                Events.fire("on_activation_start", { unit_id = "activator" })
                while State.pending_decision and step.answers[State.pending_decision.type] do
                    State.resolve_decision(step.answers[State.pending_decision.type])
                end
                assert.are.equal(step.decline_at, State.pending_decision.type)
                State.resolve_decision("decline")

                assert.are.equal(1, prompt_count, "declining at " .. step.decline_at .. " must still resume the turn")
                assert.are.equal(1, #State.players.player1.hand, "declining spends nothing")
            end

            restore_db()
        end)

        it("does not prompt when no basic Fallen in hand", function()
            State.players.player1.hand = { "NonFallenCard" }
            make_unit("activator", "player1", "TestUnit")
            setup_activation("activator")

            local decision_fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "soul_tethering" then
                    decision_fired = true
                end
                return nil
            end

            Events.fire("on_activation_start", { unit_id = "activator" })
            assert.is_false(decision_fired)
            assert.are.equal(0, prompt_count, "a trigger that never raises owes no chain-back")
        end)

        it("gates the SECOND trigger at the raise, not after the picks are spent", function()
            -- Pre-fix `_soul_tethering_used` was checked inside the callback,
            -- so a second trigger walked the whole flow and then threw the
            -- answer away.
            local restore_db = stock_card_db()
            State.players.player1.hand = { "Fallen Grunt", "Fallen Grunt" }
            make_unit("ally1", "player1", "Fallen Target")
            make_unit("activator", "player1", "TestUnit")
            setup_activation("activator")
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            Events.fire("on_activation_start", { unit_id = "activator" })
            State.resolve_decision({ card_name = "Fallen Grunt" })
            State.resolve_decision({ card_name = "ally1" })
            State.resolve_decision({ skill_name = "Power" })
            assert.are.equal(1, prompt_count)

            -- Same activation, second trigger: must not raise at all.
            Events.fire("on_activation_start", { unit_id = "activator" })
            assert.is_nil(State.pending_decision, "once per activation is enforced before any pick")
            assert.are.equal(1, prompt_count, "a trigger that never raises owes no chain-back")

            restore_db()
        end)

        it("drops the chain and resumes once when the activation ends underneath it", function()
            local restore_db = stock_card_db()
            stage()
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            Events.fire("on_activation_start", { unit_id = "activator" })
            assert.are.equal("soul_tethering", State.pending_decision.type)

            -- The activating unit dies to some other on_activation_start
            -- handler's effect while the pick is on screen.
            State.current_activation = nil
            State.units["activator"] = nil
            State.resolve_decision({ card_name = "Fallen Grunt" })

            assert.are.equal(0, prompt_count, "_prompt_action must NOT be called on a dead activation")
            assert.are.equal(1, #State.players.player1.hand, "nothing was spent")

            restore_db()
        end)

        -- =====================================================
        -- THE BURNED-LATCH HOLE (S24 Stage 8 adversarial pass)
        -- =====================================================
        -- `resume` is the ONLY thing that will ever re-prompt: _action_activate
        -- skipped its own action_choose_action precisely because this raiser
        -- left a decision up (phases.lua:367). The pre-fix `resume` was a
        -- _one_shot whose body opened with `if State.pending_decision then
        -- return end` — so ANY path reaching it while another decision held the
        -- slot SPENT the one-shot on a no-op, and the player's turn never came
        -- back. The four exits above never hit that branch (every one of them
        -- reaches `resume` with the slot already cleared), which is why they
        -- stayed green for the whole life of the bug.
        it("resumes the activation exactly once when another raiser displaces the prompt", function()
            local restore_db = stock_card_db()
            -- A later-priority on_activation_start raiser that takes the slot
            -- with a plain State.set_pending_decision — Everkeep Reliquary's
            -- shape (phases.lua:~2128). Our entry is `_queued`, so state.lua's
            -- DROP branch owes it on_refused — and fires that on_refused while
            -- the DISPLACER is sitting in the slot.
            Events.on("on_activation_start", function()
                State.set_pending_decision({
                    type = "zz_other",
                    player_key = "player1",
                    callback = function() end,
                })
            end, { source_id = "zz_other_raiser", priority = 9 })

            stage()
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            local shown = {}
            State._on_pending_decision = function(d)
                table.insert(shown, d.type)
            end

            Events.fire("on_activation_start", { unit_id = "activator" })

            assert.are.equal("zz_other", State.pending_decision.type, "the displacer owns the slot")
            assert.are.equal(0, prompt_count, "nothing may re-prompt over a live decision")

            State.resolve_decision(nil)

            assert.are.equal(1, prompt_count, "measured 0 before the fix — the turn froze permanently")
            assert.are.equal(1, #State.players.player1.hand, "nothing was spent")
            assert.are.same(
                { "soul_tethering", "zz_other" },
                shown,
                "the deferred chain-back must never be rendered — it is a queue entry that drops itself"
            )
            assert.are.equal(0, #State._decision_queue, "and it must not linger in the queue")

            restore_db()
        end)

        -- Ordering: the deferred chain-back sits at the TAIL, so a real
        -- decision already waiting still gets the slot first.
        it("lets a genuinely queued decision go first, then resumes once", function()
            local restore_db = stock_card_db()
            Events.on("on_activation_start", function()
                State.enqueue_decision({ type = "zz_queued", player_key = "player1", callback = function() end })
                State.set_pending_decision({ type = "zz_other", player_key = "player1", callback = function() end })
            end, { source_id = "zz_other_raiser", priority = 9 })

            stage()
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            Events.fire("on_activation_start", { unit_id = "activator" })
            assert.are.equal("zz_other", State.pending_decision.type)

            State.resolve_decision(nil)
            assert.are.equal("zz_queued", State.pending_decision.type, "the real decision promotes before the resume")
            assert.are.equal(0, prompt_count)

            State.resolve_decision(nil)
            assert.are.equal(1, prompt_count, "and the chain-back lands last, exactly once")

            restore_db()
        end)

        -- G4: UI_Decision._show_card_pick_panel returns false when it painted
        -- nothing (every entry invalid, or a revalidate raced the list down to
        -- empty between the raise and the render). Driven through the REAL
        -- UI_Decision.show, because the load-bearing claim is about ui.lua:
        -- an empty panel is NOT a refusal — show() still returns true, the HUD
        -- prompt is repainted with its empty text, and the Decline button stays
        -- the only live control. So this exit is a decline, and it owes the
        -- same single chain-back as every other exit.
        it("resumes the activation exactly once when the card list renders nothing", function()
            local restore_db = stock_card_db()
            stage()
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            local render_result = nil
            State._on_pending_decision = function(d)
                if d.type == "soul_tethering" then
                    -- The list went empty between the raise and the render.
                    d.context.entries = {}
                    render_result = UI_Decision.show(d)
                end
            end

            Events.fire("on_activation_start", { unit_id = "activator" })
            State._on_pending_decision = nil

            assert.is_true(render_result, "an empty panel is not a refusal — btn1 still answers the prompt")
            assert.are.equal("soul_tethering", State.pending_decision.type, "the prompt stays live and answerable")
            assert.are.equal(0, prompt_count)

            State.resolve_decision("decline")

            assert.are.equal(1, prompt_count, "the empty-panel decline chains back like any other decline")
            assert.are.equal(1, #State.players.player1.hand, "nothing was spent")

            restore_db()
        end)

        -- =====================================================
        -- Fallen is a SUBTYPE, not a faction (G5) — BOTH halves
        -- =====================================================
        -- Soul Tethering scans twice: the hand (the card to discard) and the
        -- battlefield (the ally to copy onto). Fixing one leaves the other
        -- selecting all 36 Legion cards, so each half gets its own decisive
        -- negative: the OTHER half is stocked with a genuine Fallen card so
        -- the only thing that can suppress the prompt is the half under test.
        describe("Fallen eligibility is by subtype, not by faction substring", function()
            it("a Legion-faction card in hand WITHOUT the Fallen subtype is not discardable", function()
                -- Battlefield half is satisfied by a real Fallen ally, so a
                -- prompt here can only mean the HAND scan matched.
                State.players.player1.hand = { "Disciple of Anush-Vah" }
                make_unit("st_ally", "player1", "Dead-at-Arms", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = { hp = 10, acc = 2, def = 12, spd = 6, pow = "3/1", rng = 0 },
                })
                make_unit("st_activator", "player1", "TestUnit")
                setup_activation("st_activator")

                local decision_fired = false
                State._decision_auto_resolver = function(d)
                    if d.type == "soul_tethering" then
                        decision_fired = true
                    end
                    return nil
                end

                Events.fire("on_activation_start", { unit_id = "st_activator" })

                assert.is_false(
                    decision_fired,
                    'Disciple of Anush-Vah is subtypes {"Human"} — the hand scan must not select it'
                )
            end)

            it("a Legion-faction ally WITHOUT the Fallen subtype is not a tether target", function()
                -- Hand half is satisfied by a real Fallen card, so a prompt
                -- here can only mean the BATTLEFIELD scan matched.
                State.players.player1.hand = { "Dead-at-Arms" }
                make_unit("st_ally", "player1", "Disciple of Anush-Vah", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = { hp = 8, acc = 1, def = 11, spd = 6, pow = "3/1", rng = 6 },
                })
                make_unit("st_activator", "player1", "TestUnit")
                setup_activation("st_activator")

                local decision_fired = false
                State._decision_auto_resolver = function(d)
                    if d.type == "soul_tethering" then
                        decision_fired = true
                    end
                    return nil
                end

                Events.fire("on_activation_start", { unit_id = "st_activator" })

                assert.is_false(
                    decision_fired,
                    'Disciple of Anush-Vah is subtypes {"Human"} — the ally scan must not select it'
                )
            end)

            it("two genuine Fallen cards still prompt, with both scans hitting the real subtype", function()
                State.players.player1.hand = { "Dead-at-Arms" }
                make_unit("st_ally", "player1", "Stitched Corpse", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = { hp = 10, acc = 2, def = 11, spd = 6, pow = "3/1", rng = 0 },
                })
                -- A Legion non-Fallen ally that must be excluded from the pick.
                make_unit("st_human", "player1", "Disciple of Anush-Vah", {
                    position = { x = 2, y = 0, z = 0 },
                    stats = { hp = 8, acc = 1, def = 11, spd = 6, pow = "3/1", rng = 6 },
                })
                make_unit("st_activator", "player1", "TestUnit")
                setup_activation("st_activator")

                local ctx = nil
                State._decision_auto_resolver = function(d)
                    if d.type == "soul_tethering" then
                        ctx = d.context
                    end
                    return nil
                end

                Events.fire("on_activation_start", { unit_id = "st_activator" })

                assert.is_not_nil(ctx, "a real basic Fallen card + a real basic Fallen ally must still prompt")
                assert.are.same({ "Dead-at-Arms" }, ctx.discardable)
                assert.are.same({ "st_ally" }, ctx.allies)
            end)
        end)
    end)

    -- =========================================================
    -- 19. Martyr's Vexillum
    -- =========================================================

    describe("Martyr's Vexillum", function()
        before_each(function()
            Legacies.register("player1", "Martyr's Vexillum")
        end)

        it("absorbs damage for nearby ally when chosen", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 20,
                max_health = 20,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                health = 10,
                max_health = 10,
            })

            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    return { absorb = true }
                end
                return nil
            end

            Combat.apply_damage("ally", 5, nil, function() end)
            -- All 5 absorbed by bearer; ally untouched
            assert.are.equal(15, State.units.bearer.health)
            assert.are.equal(10, State.units.ally.health)
        end)

        -- The third instance of the S24 Stage 8 displacement hole, alongside
        -- Andravon's Protection and Caldera's Fist. This prompt's on_refused
        -- was unreachable on the displacement path because the raise was a
        -- plain State.set_pending_decision: state.lua:332 gates the whole
        -- DROP branch on `displaced._queued`, which only enqueue_decision
        -- stamps. Measured on_complete count: 0 before, 1 after.
        it("advances the damage drain exactly once when the prompt is DISPLACED", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 20,
                max_health = 20,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", { position = { x = 1, y = 0, z = 0 }, health = 10 })

            local completed = 0
            Combat.apply_damage("ally", 5, nil, function()
                completed = completed + 1
            end)
            assert.are.equal("damage_absorb", State.pending_decision.type)
            assert.are.equal(0, completed)

            State.set_pending_decision({ type = "zz_displacer", callback = function() end })

            assert.are.equal(1, completed, "measured 0 before the fix — the damage chain stalled forever")
            assert.are.equal(5, State.units.ally.health, "the unabsorbed hit lands")
            assert.are.equal(20, State.units.bearer.health, "the bearer absorbed nothing")

            State.resolve_decision(nil)
            assert.are.equal(1, completed, "not twice (S19)")
        end)

        it("waits behind a live prompt instead of clobbering it", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 20,
                max_health = 20,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", { position = { x = 1, y = 0, z = 0 }, health = 10 })
            State.set_pending_decision({ type = "zz_incumbent", callback = function() end })

            local completed = 0
            Combat.apply_damage("ally", 5, nil, function()
                completed = completed + 1
            end)

            assert.are.equal("zz_incumbent", State.pending_decision.type)
            assert.are.equal("damage_absorb", State._decision_queue[1].type)
            assert.are.equal(0, completed)

            State.resolve_decision(nil)
            assert.are.equal("damage_absorb", State.pending_decision.type)

            State.resolve_decision({ absorb = true })
            assert.are.equal(1, completed)
            assert.are.equal(15, State.units.bearer.health)
            assert.are.equal(10, State.units.ally.health)
        end)

        -- Stale in the queue: the bearer dies before the entry is promoted, so
        -- there is nothing left to absorb with. The drain drops a
        -- revalidate==false entry SILENTLY (no on_refused), so the revalidate
        -- itself owes the continuation's done().
        it("advances the damage drain exactly once when the bearer dies before promotion", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 20,
                max_health = 20,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", { position = { x = 1, y = 0, z = 0 }, health = 10 })
            State.set_pending_decision({ type = "zz_incumbent", callback = function() end })

            local completed = 0
            Combat.apply_damage("ally", 5, nil, function()
                completed = completed + 1
            end)
            assert.are.equal(1, #State._decision_queue)

            State.units.bearer.health = 0
            State.resolve_decision(nil)

            assert.is_nil(State.pending_decision, "a dead bearer must not be offered as an absorber")
            assert.are.equal(1, completed)
            assert.are.equal(5, State.units.ally.health)
        end)

        it("overflow damage routes to original target", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 3,
                max_health = 20,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                health = 10,
                max_health = 10,
            })

            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    return { absorb = true }
                end
                return nil
            end

            Combat.apply_damage("ally", 5, nil, function() end)
            -- Bearer absorbs 3 (down to 0); overflow 2 hits ally. S110
            -- amendment: a bearer at 0 is DEFEATED now (it used to be pinned
            -- on the board at 0 HP -- the play-test defect).
            assert.is_nil(State.units.bearer)
            assert.are.equal(8, State.units.ally.health)
        end)

        it("bearer defeat from absorb fires on_lethal_damage", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 3,
                max_health = 20,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                health = 10,
                max_health = 10,
            })

            local lethal_fired = false
            Events.on("on_lethal_damage", function(data)
                if data.target_id == "bearer" then
                    lethal_fired = true
                end
            end, { source_id = "test:vex_lethal", priority = 5 })

            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    return { absorb = true }
                end
                return nil
            end

            Combat.apply_damage("ally", 5, nil, function() end)
            assert.is_true(lethal_fired)
        end)

        it("no prompt when bearer is the target", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 10,
                max_health = 10,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                health = 10,
                max_health = 10,
            })

            local prompt_count = 0
            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    prompt_count = prompt_count + 1
                    return { absorb = true }
                end
                return nil
            end

            Combat.apply_damage("bearer", 3, nil, function() end)
            assert.are.equal(0, prompt_count)
            assert.are.equal(7, State.units.bearer.health)
        end)

        it("no prompt when bearer hp is 0", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 0,
                max_health = 10,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                health = 10,
                max_health = 10,
            })

            local prompt_count = 0
            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    prompt_count = prompt_count + 1
                    return { absorb = true }
                end
                return nil
            end

            Combat.apply_damage("ally", 3, nil, function() end)
            assert.are.equal(0, prompt_count)
            assert.are.equal(7, State.units.ally.health)
        end)

        it("queues a continuation on the damage pipeline (defers actual absorb)", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 10,
                max_health = 10,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                health = 10,
                max_health = 10,
            })

            local payload = Events.fire_pipeline("on_damage_about_to_be_dealt", {
                target_id = "ally",
                amount = 5,
                original_amount = 5,
                continuations = {},
            })

            assert.is_table(payload.continuations)
            assert.are.equal(1, #payload.continuations)
            assert.is_function(payload.continuations[1])
            -- Bearer untouched until the continuation is drained
            assert.are.equal(10, State.units.bearer.health)
        end)

        -- 2026-08-03 second re-audit Item 1 Part B: Martyr's Vexillum runs
        -- as a continuation under combat.lua's on_damage_about_to_be_dealt
        -- drain and calls done() ONLY from inside its decision callback
        -- (effects/legacies.lua:~1285-1325). This raiser was NOT in the
        -- audit's named list (Persist / Protection / Distract) -- found by
        -- sweeping every `table.insert(*.continuations, function(done) ...
        -- State.set_pending_decision` shape in lua/. A render failure must
        -- still advance the drain exactly once.
        it("a render failure (on_refused) still completes the damage exactly once, with no absorb applied", function()
            State._on_pending_decision = function(d)
                if d.type == "damage_absorb" then
                    error("UI hook blew up rendering the damage_absorb prompt")
                end
            end
            make_unit("bearer_refused", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 20,
                max_health = 20,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally_refused", "player1", "TestUnit", {
                position = { x = 1, y = 0, z = 0 },
                health = 10,
                max_health = 10,
            })

            local completed = 0
            Combat.apply_damage("ally_refused", 5, nil, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.pending_decision)
            assert.are.equal(20, State.units.bearer_refused.health, "no absorb must have been applied")
            assert.are.equal(5, State.units.ally_refused.health, "full damage must land on the original target")
            State._on_pending_decision = nil
        end)

        it('ally within 3" of bearer heals +2 on own activation', function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 10,
                max_health = 10,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 2, y = 0, z = 0 },
                health = 4,
                max_health = 10,
            })

            Events.fire("on_activation_start", { unit_id = "ally" })
            assert.are.equal(6, State.units.ally.health)
        end)

        it('ally outside 3" of bearer does not heal', function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 10,
                max_health = 10,
                attachments = { "Martyr's Vexillum" },
            })
            make_unit("far_ally", "player1", "TestUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 4,
                max_health = 10,
            })

            Events.fire("on_activation_start", { unit_id = "far_ally" })
            assert.are.equal(4, State.units.far_ally.health)
        end)

        it("bearer's own Regeneration self-heal is suppressed", function()
            make_unit("bearer", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                health = 5,
                max_health = 10,
                attachments = { "Martyr's Vexillum" },
                skills = { { name = "Regeneration", level = 2 } },
            })
            EffectRegistry.register_unit_skills("bearer")
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 2, y = 0, z = 0 },
                health = 10,
                max_health = 10,
            })

            Events.fire("on_activation_start", { unit_id = "bearer" })
            -- Bearer stays at 5 (self-Regen suppressed; aura doesn't target bearer)
            assert.are.equal(5, State.units.bearer.health)
        end)

        -- =====================================================
        -- G6: 'within 3 inches' is rim-to-rim, not centre-to-centre
        -- =====================================================
        -- Both of the Vexillum's ranges ("absorb damage for allies within 3
        -- inches" and "Regeneration is active only when other allies are
        -- within 3 inches") were measured with raw Movement.distance, which is
        -- centre-to-centre and so mis-measures by two base radii. The tests in
        -- the parent block use 1"/2"/5" separations, where both metrics agree
        -- — they cannot tell the two apart. 4.4" apart is the band where they
        -- disagree: centre 4.4" is outside 3", rim 4.4 − 0.75 − 0.75 = 2.9" is
        -- inside it.
        --
        -- Same minimal rim-to-rim stub as the Death's Whisper block above: this
        -- file never requires "bridge", so Movement.is_within's
        -- `if Bridge and Bridge.within_rim` branch (movement.lua:233) would
        -- otherwise fall through to the centre-to-centre fallback and these
        -- tests would prove nothing. Scoped to this describe so the parent
        -- block's dozens of other distance-consuming call sites are untouched.
        -- 0.75 matches bridge.lua's FALLBACK_BASE_RADIUS_INCHES, which is what
        -- Bridge.get_base_radius returns for a GUID with no spawned standee —
        -- exactly this spec file's situation.
        describe('rim-to-rim "within 3 inches" (G6)', function()
            local saved_bridge

            before_each(function()
                saved_bridge = _G.Bridge
                _G.Bridge = {
                    get_base_radius = function()
                        return 0.75
                    end,
                    within_rim = function(uid_a, uid_b, range_inches)
                        local ua = State.units[uid_a]
                        local ub = State.units[uid_b]
                        if not ua or not ub then
                            return false
                        end
                        local center = Movement.to_inches(Movement.distance(ua.position, ub.position))
                        local rim = math.max(0, center - 0.75 - 0.75)
                        return rim <= range_inches + 0.001
                    end,
                }
            end)

            after_each(function()
                _G.Bridge = saved_bridge
            end)

            it('absorbs for an ally outside 3" centre-to-centre but within 3" rim-to-rim', function()
                make_unit("rim_bearer", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    health = 20,
                    max_health = 20,
                    attachments = { "Martyr's Vexillum" },
                })
                make_unit("rim_ally", "player1", "TestUnit", {
                    position = { x = 4.4, y = 0, z = 0 },
                    health = 10,
                    max_health = 10,
                })

                State._decision_auto_resolver = function(d)
                    if d.type == "damage_absorb" then
                        return { absorb = true }
                    end
                    return nil
                end

                Combat.apply_damage("rim_ally", 5, nil, function() end)

                assert.are.equal(15, State.units.rim_bearer.health, 'rim distance is 2.9" — the bearer must absorb')
                assert.are.equal(10, State.units.rim_ally.health)
            end)

            it('still declines for an ally genuinely outside 3" rim-to-rim', function()
                make_unit("rim_bearer", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    health = 20,
                    max_health = 20,
                    attachments = { "Martyr's Vexillum" },
                })
                make_unit("rim_far", "player1", "TestUnit", {
                    -- rim = 6 − 1.5 = 4.5" > 3"
                    position = { x = 6, y = 0, z = 0 },
                    health = 10,
                    max_health = 10,
                })

                local prompt_count = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "damage_absorb" then
                        prompt_count = prompt_count + 1
                        return { absorb = true }
                    end
                    return nil
                end

                Combat.apply_damage("rim_far", 5, nil, function() end)

                assert.are.equal(0, prompt_count)
                assert.are.equal(20, State.units.rim_bearer.health)
                assert.are.equal(5, State.units.rim_far.health)
            end)

            it('Regeneration aura reaches an ally within 3" rim-to-rim but outside it centre-to-centre', function()
                make_unit("rim_bearer", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    health = 10,
                    max_health = 10,
                    attachments = { "Martyr's Vexillum" },
                })
                make_unit("rim_ally", "player1", "TestUnit", {
                    position = { x = 4.4, y = 0, z = 0 },
                    health = 4,
                    max_health = 10,
                })

                Events.fire("on_activation_start", { unit_id = "rim_ally" })

                assert.are.equal(6, State.units.rim_ally.health, 'rim distance is 2.9" — the aura must reach')
            end)

            it('Regeneration aura still stops at an ally genuinely outside 3" rim-to-rim', function()
                make_unit("rim_bearer", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    health = 10,
                    max_health = 10,
                    attachments = { "Martyr's Vexillum" },
                })
                make_unit("rim_far", "player1", "TestUnit", {
                    position = { x = 6, y = 0, z = 0 },
                    health = 4,
                    max_health = 10,
                })

                Events.fire("on_activation_start", { unit_id = "rim_far" })

                assert.are.equal(4, State.units.rim_far.health)
            end)
        end)
    end)

    -- =========================================================
    -- 20. Everkeep Reliquary — moved to active-relic flow (Phase 2H-37).
    -- Coverage lives in spec/regression_everkeep_activation_flow_spec.lua
    -- since the relic is no longer a Legacy event handler.
    -- =========================================================

    -- =========================================================
    -- 21. Tempest Scepter
    -- =========================================================

    describe("Tempest Scepter", function()
        before_each(function()
            Legacies.register("player1", "Tempest Scepter")
        end)

        it("auto-registers the on_attack_resolved handler when equipped via EffectRegistry", function()
            -- Reset Events to drop the before_each registration; verify equip
            -- alone is enough to wire Tempest's LoS-path attack handler.
            Events.reset()
            EffectRegistry.reset()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Tempest Scepter"] = { card_type = "relic", echo_cost = 0, skills = {} }

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = {},
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            EffectRegistry.equip_attachment("attacker", "Tempest Scepter")
            make_unit("path_unit", "player2", "TestUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
                health = 20,
            })

            Combat._die_override = 15
            Combat._die_override_persist = true
            Events.fire("on_attack_resolved", {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "ranged",
                result = { damage = 6, result_type = "hit" },
            })

            assert.is_true(
                State.units.path_unit.health < 20,
                "expected Tempest Scepter LoS-path damage after equip auto-registration"
            )

            Combat._die_override_persist = false
            CARD_DB = saved_db
        end)

        it("rolls a separate ranged attack against each on-line unit", function()
            -- FAQ-compliant: each path unit gets its own die-rolled attack
            -- (not mirror of source attack). die_override=15 makes them hit.
            Combat._die_override = 15
            Combat._die_override_persist = true

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = { "Tempest Scepter" },
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            make_unit("path_unit", "player2", "TestUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
                health = 20,
            })

            Events.fire("on_attack_resolved", {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "ranged",
                result = { damage = 0, result_type = "miss" },
            })

            -- Even though source attack was a miss (damage=0), Tempest still
            -- resolves a fresh attack — so path_unit takes damage.
            assert.is_true(
                State.units.path_unit.health < 20,
                "expected fresh attack roll regardless of source-attack damage; got HP="
                    .. tostring(State.units.path_unit.health)
            )

            Combat._die_override_persist = false
        end)

        it("does not damage units off to the side of the line", function()
            Combat._die_override = 15
            Combat._die_override_persist = true

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = { "Tempest Scepter" },
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            -- Off-line enemy: 5" perpendicular from the line, but still inside
            -- the legacy heuristic's "closer to both endpoints than total"
            -- circle. Line-segment intersection must exclude it.
            make_unit("side_unit", "player2", "TestUnit", {
                position = { x = 5, y = 0, z = 5 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
                health = 20,
            })

            Events.fire("on_attack_resolved", {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "ranged",
                result = { damage = 7, result_type = "hit" },
            })

            assert.are.equal(20, State.units.side_unit.health, "off-line unit untouched")
            Combat._die_override_persist = false
        end)

        it("damages friendly units in the path (FAQ: friendly fire)", function()
            Combat._die_override = 15
            Combat._die_override_persist = true

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = { "Tempest Scepter" },
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            make_unit("ally", "player1", "TestUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
                health = 20,
            })

            Events.fire("on_attack_resolved", {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "ranged",
                result = { damage = 7, result_type = "hit" },
            })

            assert.is_true(
                State.units.ally.health < 20,
                "FAQ: Tempest hits friendlies too; got ally HP=" .. tostring(State.units.ally.health)
            )
            Combat._die_override_persist = false
        end)

        it("does not trigger on melee attacks", function()
            Combat._die_override = 15
            Combat._die_override_persist = true

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = { "Tempest Scepter" },
            })
            make_unit("path_unit", "player2", "TestUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
            })

            Events.fire("on_attack_resolved", {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "melee",
                result = { damage = 7, result_type = "hit" },
            })

            assert.are.equal(20, State.units.path_unit.health)
            Combat._die_override_persist = false
        end)

        it("queues path attacks as continuation when caller supports it", function()
            -- Phase 2H-37: Tempest must push its dice loop onto
            -- attack_event.continuations so the perform_attack drain runs
            -- it AFTER post-hit retaliators. Without this, multiple
            -- Combat.roll_die calls overwrite each other's pending decision
            -- and freeze the game.
            Combat._die_override = 15
            Combat._die_override_persist = true

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = { "Tempest Scepter" },
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            make_unit("path_unit", "player2", "TestUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
                health = 20,
            })

            local event = {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "ranged",
                result = { damage = 5, result_type = "hit" },
                retaliators = {},
                continuations = {},
            }
            Events.fire("on_attack_resolved", event)

            -- Handler must have registered a continuation, not run the drain.
            assert.are.equal(1, #event.continuations, "Tempest should push exactly one continuation")
            assert.are.equal(20, State.units.path_unit.health, "drain must not run before caller invokes continuation")

            -- Run the continuation; path_unit should now take damage.
            local done_called = false
            event.continuations[1](function()
                done_called = true
            end)
            assert.is_true(done_called, "continuation must call done()")
            assert.is_true(State.units.path_unit.health < 20, "path_unit damaged after continuation drain")

            Combat._die_override_persist = false
        end)

        -- 2026-08-04 sweep Item 2: path_drain's done() is reachable only
        -- through Combat.roll_die's callback (effects/legacies.lua:~1572-
        -- 1593). A render failure at the die_roll prompt must advance the
        -- drain (skip this path target) instead of stalling it forever --
        -- and must NEVER fabricate a fictitious roll result, so path_unit
        -- must take no damage from the skipped attack.
        it("advances its own drain instead of stalling when the die_roll prompt is refused", function()
            Combat._die_override = nil

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = { "Tempest Scepter" },
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            make_unit("path_unit", "player2", "TestUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
                health = 20,
            })

            State._on_pending_decision = function(d)
                if d.type == "die_roll" then
                    error("UI hook blew up rendering the die_roll prompt")
                end
            end

            local event = {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "ranged",
                result = { damage = 5, result_type = "hit" },
                retaliators = {},
                continuations = {},
            }
            Events.fire("on_attack_resolved", event)
            assert.are.equal(1, #event.continuations)

            local done_called = false
            event.continuations[1](function()
                done_called = true
            end)

            assert.is_true(done_called, "path_drain must complete despite the refused die_roll prompt")
            assert.are.equal(
                20,
                State.units.path_unit.health,
                "a refusal must skip the attack, never fabricate a roll result"
            )
            assert.is_nil(State.pending_decision)
            State._on_pending_decision = nil
        end)

        it("handles array-form positions {x,y,z}", function()
            -- Regression: gameplay positions arrive as array form {x,y,z}.
            -- Without an array/map accessor, the handler raises
            -- "attempt to perform arithmetic on a nil value" and freezes
            -- the game loop (NRE in Events.fire from State.resolve_decision).
            Combat._die_override = 15
            Combat._die_override_persist = true

            make_unit("attacker", "player1", "TestUnit", {
                position = { 0, 0, 0 },
                attachments = { "Tempest Scepter" },
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            make_unit("path_unit", "player2", "TestUnit", {
                position = { 5, 0, 0 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { 10, 0, 0 },
                health = 20,
            })

            assert.has_no.errors(function()
                Events.fire("on_attack_resolved", {
                    attacker_id = "attacker",
                    target_id = "target",
                    attack_type = "ranged",
                    result = { damage = 7, result_type = "hit" },
                })
            end)
            assert.is_true(State.units.path_unit.health < 20, "array-form positions must work")
            Combat._die_override_persist = false
        end)
    end)

    -- =========================================================
    -- Sub-activation infrastructure
    -- =========================================================

    describe("Sub-activation", function()
        it("saves and restores activation state", function()
            make_unit("main", "player1", "TestUnit")
            make_unit("sub", "player2", "TestUnit")
            setup_activation("main")
            State.current_activation.ap = 1

            Actions.begin_sub_activation("sub", 2, { controlled_by = "player1" })

            assert.are.equal("sub", State.current_activation.unit_id)
            assert.are.equal(2, State.current_activation.ap)
            assert.is_true(State.current_activation.is_sub_activation)

            Actions.end_sub_activation()

            assert.are.equal("main", State.current_activation.unit_id)
            assert.are.equal(1, State.current_activation.ap)
        end)
    end)

    -- =========================================================
    -- 22. Last Wail (Phase C Task 6 / C5,
    -- docs/superpowers/plans/2026-08-04-phase-c-reactive-prompts.md).
    --
    -- "Armored Revenant" is a REAL CARD_DB basic unit with
    -- subtypes = {"Construct", "Spirit"} (G5 -- Spirit is a subtype, never a
    -- faction; string.find(card.faction, "Spirit") on the pre-fix handler
    -- was always false since no card's faction string ever contains it).
    --
    -- These specs stub Phases._run_granted_ap_action, mirroring how
    -- spec/phases_spec.lua itself tests _run_granted_ap_action by stubbing
    -- Actions.execute_granted_ap_action one layer down, and how the
    -- Relentless Surge describe block above stubs Phases._prompt_granted_move
    -- -- the boundary this file owns is Legacies' OWN wiring (confirm-first
    -- ordering, the grant shape, begin/end sub-activation, the re-entrancy
    -- guard, the G2 continuation shape); the real granted-AP attack/move/
    -- skill machinery underneath is exercised by phases_spec.lua /
    -- actions_spec.lua, and end-to-end through the REAL UI globals by
    -- test_harness.lua's s23ui.last_wail_* scenarios (G8).
    -- =========================================================

    describe("Last Wail", function()
        local saved_run_granted_ap_action

        before_each(function()
            Legacies.register("player1", "Last Wail")
            saved_run_granted_ap_action = Phases._run_granted_ap_action
            Actions._saved_activation = nil
            Legacies._last_wail_active = false
        end)

        after_each(function()
            Phases._run_granted_ap_action = saved_run_granted_ap_action
            State._on_pending_decision = nil
            Actions._saved_activation = nil
            Legacies._last_wail_active = false
        end)

        -- Fix round 1 (2026-08-04 Phase C Task 6 review), Finding 3: all
        -- specs below that need the decision to actually raise now go
        -- through the REAL Combat.apply_damage 4-arg (async) form instead of
        -- a bare Events.fire("on_lethal_damage", ...) -- a bare fire never
        -- seeds data.continuations, and the fixed handler now DECLINES
        -- (returns immediately) whenever data.continuations is nil (see the
        -- dedicated "does not fire on a synchronous 3-arg caller" spec
        -- below). Firing the bare event would therefore no longer reach any
        -- of this code at all.

        it("raises last_wail with the correct payload; nothing is mutated before the player answers", function()
            make_unit("spirit", "player1", "Armored Revenant", { health = 0, max_health = 12 })

            local seen
            State._decision_auto_resolver = function(d)
                if d.type == "last_wail" then
                    seen = d
                    -- The acceptance requirement: the confirm prompt comes
                    -- FIRST. Assert INSIDE the resolver, before returning a
                    -- choice, that nothing has been mutated yet -- the
                    -- pre-fix handler restored 1 HP and opened a
                    -- sub-activation before ever prompting.
                    assert.are.equal(0, State.units.spirit.health)
                    assert.is_nil(State.current_activation)
                    assert.is_nil(Actions._saved_activation)
                    assert.is_false(Legacies._last_wail_active)
                    return { last_wail = false }
                end
                return nil
            end

            Combat.apply_damage("spirit", 5, {}, function() end)

            assert.is_not_nil(seen, "last_wail decision was raised")
            assert.are.equal("player1", seen.player_key)
            assert.are.equal("spirit", seen.context.unit_id)
            assert.are.equal("Armored Revenant", seen.context.card_name)
            assert.are.equal(2, seen.context.ap)
        end)

        it("triggers via the unit.spirit_type fallback even without the Spirit subtype", function()
            make_unit("spirit", "player1", "TestUnit", { health = 0 })
            State.units.spirit.spirit_type = true

            local fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "last_wail" then
                    fired = true
                end
                return nil
            end

            Combat.apply_damage("spirit", 5, {}, function() end)
            assert.is_true(fired)
        end)

        it("does not trigger for a non-Spirit ally", function()
            make_unit("ally", "player1", "TestUnit", { health = 0 })

            local fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "last_wail" then
                    fired = true
                end
                return nil
            end

            Combat.apply_damage("ally", 5, {}, function() end)
            assert.is_false(fired)
        end)

        it("does not trigger for an enemy Spirit (owned by the other player)", function()
            make_unit("enemy_spirit", "player2", "Armored Revenant", { health = 0, max_health = 12 })

            local fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "last_wail" then
                    fired = true
                end
                return nil
            end

            Combat.apply_damage("enemy_spirit", 5, {}, function() end)
            assert.is_false(fired)
        end)

        -- Fix round 1, Finding 3: legacies.lua:2536 used to fall back to
        -- `run(function() end)` whenever data.continuations was nil,
        -- presented as a "spec harness / sync caller" convenience. It is
        -- NOT spec-only: terrain.lua's apply_hazardous_damage (and DoT /
        -- skill / granted-attack / swift-spell damage) all call the 3-arg
        -- SYNCHRONOUS Combat.apply_damage form and then run check_defeat +
        -- process_defeat immediately, in the SAME tick. Even though the old
        -- code still raised a real, clickable confirm prompt in that case,
        -- the caller has ALREADY decided the unit's fate before a live
        -- player could possibly answer it -- a real TTS button click cannot
        -- preempt currently-executing Lua. Clicking Yes on that prompt
        -- would silently no-op (the callback's own State.units[spirit_id]
        -- re-fetch guard finds nothing once process_defeat has run). This
        -- reproduces terrain.lua's apply_hazardous_damage call shape
        -- exactly and pins the decline.
        it(
            "does not fire on a synchronous 3-arg Combat.apply_damage caller (Stage-1 coverage "
                .. "boundary, mirrors Persist/Protection/Distract's IDENTICAL documented gap) -- "
                .. "avoids raising a prompt the caller has already raced past",
            function()
                make_unit("spirit", "player1", "Armored Revenant", { health = 12, max_health = 12 })

                local decision_called = false
                State._decision_auto_resolver = function(d)
                    if d.type == "last_wail" then
                        decision_called = true
                    end
                    return { last_wail = true }
                end

                -- Exact shape of terrain.lua's apply_hazardous_damage: 3-arg
                -- Combat.apply_damage (no on_complete, so async_ok is false
                -- and on_lethal_damage's payload.continuations is nil)
                -- immediately followed by check_defeat + process_defeat, in
                -- the SAME synchronous tick.
                Combat.apply_damage("spirit", 99, { source = "terrain" })
                if State.units.spirit and Combat.check_defeat("spirit") then
                    Combat.process_defeat("spirit", nil)
                end

                assert.is_false(decision_called, "last_wail must not raise a prompt the caller has already raced past")
                assert.is_nil(
                    State.units.spirit,
                    "the unit is removed immediately -- no reaction window for this caller shape"
                )
                assert.is_nil(Actions._saved_activation)
                assert.is_false(Legacies._last_wail_active)
            end
        )

        it(
            "Yes begins a 2 AP sub-activation for the spirit, pushes the grant, and restores "
                .. "the ORIGINAL activation once the sub-activation concludes",
            function()
                make_unit("main_unit", "player1", "TestUnit")
                setup_activation("main_unit")
                make_unit("spirit", "player1", "Armored Revenant", { health = 12, max_health = 12 })

                local captured_entry, captured_continue
                Phases._run_granted_ap_action = function(entry, continue)
                    captured_entry = entry
                    captured_continue = continue
                end

                State._decision_auto_resolver = function(d)
                    if d.type == "last_wail" then
                        return { last_wail = true }
                    end
                    return nil
                end

                Combat.apply_damage("spirit", 99, {}, function() end)

                assert.is_not_nil(captured_entry, "Phases._run_granted_ap_action was invoked")
                assert.are.equal("spirit", captured_entry.unit_id)
                assert.are.equal("ap_action", captured_entry.action)
                assert.are.equal(2, captured_entry.ap_budget)
                -- S86: "perform AN action that costs up to 2 AP" -- one action,
                -- not Entrap the Mind's spendable balance.
                assert.is_nil(captured_entry.ap_balance)
                assert.are.equal(1, State.units.spirit.health, "restored to 1 HP so the unit can act")
                assert.are.equal("spirit", State.current_activation.unit_id, "sub-activation is live")
                assert.are.equal("player1", State.current_activation.controlled_by)
                assert.are.equal("main_unit", Actions._saved_activation.unit_id, "original activation stashed")
                assert.is_true(Legacies._last_wail_active)

                -- The sub-activation concludes (an attack/move/skill sub-action
                -- consumed the grant, or the player pressed End).
                captured_continue()

                assert.are.equal("main_unit", State.current_activation.unit_id, "original activation restored")
                assert.is_nil(Actions._saved_activation)
                assert.are.equal(0, State.units.spirit.health, "health set back to 0 so the death can finalize")
                assert.is_false(Legacies._last_wail_active)
            end
        )

        -- -----------------------------------------------------------------
        -- S24 Stage 4: REACTION REACHABILITY through the real granted-AP
        -- machinery (not "the attack resolved").
        --
        -- Every parting-attack spec in this block stubs
        -- Phases._run_granted_ap_action (see the block header above), so no
        -- attack ever resolves and Actions.execute_granted_ap_action is
        -- never entered -- which is exactly where the 3-arg
        -- Combat.apply_damage lived (actions.lua's granted-attack branch,
        -- fixed 2026-08-05 by commit 3bcb48d). apply_damage seeds
        -- payload.continuations only when an on_complete is supplied
        -- (`async_ok = on_complete ~= nil`, combat.lua:397), and that table
        -- is the ONLY channel the defer-pattern reactive skills can suspend
        -- on (Persist's gate: effects/templates.lua:820-828). So the
        -- defender's Persist could not possibly be observed from here, all
        -- 11 specs stayed green, and a human found the bug at the table.
        --
        -- spec/actions_spec.lua's "lets the defender's Persist fire against
        -- a granted AP-action attack" pins the same fix, but it calls
        -- Actions.execute_granted_ap_action DIRECTLY with a hand-built
        -- State.current_activation -- it never goes through Last Wail,
        -- on_lethal_damage, or the continuations drain, so it cannot tell
        -- whether the composition of the two is reachable.
        --
        -- The two specs below therefore use the REAL, unstubbed
        -- Phases._run_granted_ap_action and assert that the defender's
        -- reaction is RAISED and that the flow SUSPENDS on it. Asserting
        -- only "the target lost health" would have passed WITH the bug
        -- present -- the attack always landed; it was the reaction that was
        -- silently unreachable.
        --
        -- Frame: player2's `killer` is mid-activation (it is what killed the
        -- spirit); the Persist bearer is a SEPARATE player2 unit adjacent to
        -- the spirit. The bearer must not be the activating unit --
        -- begin_activation exhausts at activation START (actions.lua:139)
        -- and Persist costs an exhaust, so a bearer that is also the active
        -- unit no-ops (templates_spec.lua's "does not prompt when the bearer
        -- is already exhausted").
        -- -----------------------------------------------------------------

        ---Spirit (player1) dies to player2's mid-activation `killer`; the
        ---parting attack is aimed at `enemy`, a refreshed player2 Persist
        ---bearer standing 0.5" away (melee-valid). The spirit's POW hit is
        ---exactly `enemy`'s full HP, so Persist is the only thing between
        ---the defender and defeat.
        local function setup_last_wail_persist_scenario()
            make_unit("killer", "player2", "TestUnit", { position = { x = 20, y = 0, z = 0 } })
            setup_activation("killer")
            make_unit("spirit", "player1", "Armored Revenant", {
                position = { x = 0, y = 0, z = 0 },
                health = 12,
                max_health = 12,
                stats = { acc = 5, pow = "10/2", rng = 0, spd = 4, def = 3, hp = 12 },
            })
            make_unit("enemy", "player2", "TestUnit", {
                position = { x = 0.5, y = 0, z = 0 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = { { name = "Persist", level = 1 } },
            })
            -- make_unit only records unit.skills; the handlers exist only
            -- once they are registered (the file's own pattern).
            EffectRegistry.register_unit_skills("enemy")
            -- 18 + acc 5 clears def 3 -> "hit" -> 10 damage == enemy's full
            -- HP, so on_damage_about_to_be_dealt is genuinely lethal and
            -- Persist's post-reduction lethality re-check passes.
            Combat._die_override = 18
        end

        it(
            "Yes: the granted parting attack RAISES the defender's Persist prompt and SUSPENDS on "
                .. "it (reaction reachability -- the assertion that fails against the pre-3bcb48d "
                .. "3-arg Combat.apply_damage, where the attack still landed but no reaction could)",
            function()
                setup_last_wail_persist_scenario()

                local dealt_count = 0
                Events.on("on_damage_dealt", function(data)
                    if data.target_id == "spirit" then
                        dealt_count = dealt_count + 1
                    end
                end)

                local completed = 0
                local persist_seen = false
                local persist_player, enemy_hp_at_prompt, spirit_hp_at_prompt, completed_at_prompt

                -- Driving the chain with the render hook (rather than
                -- State._decision_auto_resolver) is what lets the REAL
                -- _run_granted_ap_action raise its own nested prompts -- the
                -- same "a hook can resolve decision_data INLINE" pattern the
                -- two refusal specs at the bottom of this block use.
                State._on_pending_decision = function(d)
                    if d.type == "last_wail" then
                        State.resolve_decision({ last_wail = true })
                        return
                    end
                    if d.type == "action_granted_ap_choose" then
                        -- The envelope _run_granted_ap_action branches on
                        -- for an attack sub-action (phases.lua's
                        -- `choice.target_id` branch).
                        State.resolve_decision({ target_id = "enemy", attack_type = "melee" })
                        return
                    end
                    if d.type == "persist" then
                        persist_seen = true
                        persist_player = d.player_key
                        enemy_hp_at_prompt = State.units.enemy.health
                        spirit_hp_at_prompt = State.units.spirit and State.units.spirit.health
                        completed_at_prompt = completed
                        State.resolve_decision({ persist = true })
                        return
                    end
                end

                Combat.apply_damage("spirit", 99, {
                    source = "attack",
                    source_unit_id = "killer",
                    source_context = { attack_result = "hit" },
                }, function()
                    completed = completed + 1
                end)

                -- THE load-bearing assertion. Not "enemy.health < 10".
                assert.is_true(
                    persist_seen,
                    "the granted parting attack must RAISE the defender's persist prompt -- with the "
                        .. "3-arg Combat.apply_damage the attack still hit for full damage, but "
                        .. "payload.continuations was nil so Persist returned at its gate and the "
                        .. "defender simply died with no prompt"
                )
                assert.are.equal("player2", persist_player, "the prompt is routed to the DEFENDER's seat")
                assert.are.equal(
                    10,
                    enemy_hp_at_prompt,
                    "nothing is mutated before the answer -- Persist defers via the continuations channel"
                )
                assert.are.equal(1, spirit_hp_at_prompt, "the spirit is alive at 1 HP while its parting shot resolves")
                assert.are.equal(
                    0,
                    completed_at_prompt,
                    "the whole on_lethal_damage drain is still suspended while the defender answers"
                )

                -- Persist actually took effect once answered.
                assert.is_not_nil(State.units.enemy, "Persist must keep the bearer alive")
                assert.are.equal(1, State.units.enemy.health)
                assert.is_true(State.units.enemy.exhausted)

                -- Drain integrity, same shape as the neighbouring specs:
                -- not zero (frozen chain), not twice (S19 double-application).
                assert.are.equal(1, dealt_count, "on_damage_dealt fires exactly once for the spirit")
                assert.are.equal(1, completed, "on_complete fires exactly once")

                -- No residue: the sub-activation was torn down and the
                -- killer's own activation handed back.
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
                assert.is_nil(Actions._saved_activation)
                assert.is_false(Legacies._last_wail_active)
                assert.are.equal("killer", State.current_activation.unit_id, "original activation restored")
                assert.are.equal(0, State.units.spirit.health, "health set back to 0 so the death can finalize")
            end
        )

        -- The structural negative control. The spec above proves the
        -- reaction is reachable TODAY; this one pins WHY, so a future
        -- refactor of the granted-attack branch cannot silently drop the
        -- tail argument again and leave every reactive skill on this path
        -- unreachable with no test going red.
        it("routes the granted parting attack's damage through the 4-arg (async) Combat.apply_damage", function()
            setup_last_wail_persist_scenario()

            local saved_apply_damage = Combat.apply_damage
            local async_flags = {}
            Combat.apply_damage = function(target_id, amount, context, on_complete)
                if target_id == "enemy" then
                    table.insert(async_flags, on_complete ~= nil)
                end
                return saved_apply_damage(target_id, amount, context, on_complete)
            end

            State._on_pending_decision = function(d)
                if d.type == "last_wail" then
                    State.resolve_decision({ last_wail = true })
                    return
                end
                if d.type == "action_granted_ap_choose" then
                    State.resolve_decision({ target_id = "enemy", attack_type = "melee" })
                    return
                end
                if d.type == "persist" then
                    State.resolve_decision({ persist = true })
                    return
                end
            end

            -- pcall'd with the restore OUTSIDE it: this spec wraps a shared
            -- engine method, and an unguarded throw in the driving call would
            -- leave Combat.apply_damage wrapped, closing over a stale
            -- saved_apply_damage, for every later test in the file. The
            -- file-level _tts_mock.restore() would in fact cover it today, but
            -- a spec should not be silently coupled to the isolation harness
            -- for its own correctness (S24 Stage 4 review).
            local drive_ok, drive_err = pcall(function()
                Combat.apply_damage("spirit", 99, {
                    source = "attack",
                    source_unit_id = "killer",
                    source_context = { attack_result = "hit" },
                }, function() end)
            end)

            Combat.apply_damage = saved_apply_damage
            if not drive_ok then
                error(drive_err)
            end

            assert.is_true(#async_flags > 0, "the parting attack must actually deal damage to the defender")
            for i = 1, #async_flags do
                assert.is_true(
                    async_flags[i],
                    "Combat.apply_damage call #"
                        .. i
                        .. " against the defender passed no on_complete -- payload.continuations "
                        .. "would be nil and every defer-pattern reaction (Persist/Protection/"
                        .. "Distract) silently unreachable"
                )
            end
        end)

        -- Fix round 1, Finding 1: the pre-fix finish() restored
        -- Actions._saved_activation VERBATIM, with no check that the unit it
        -- names is still alive. P2's unit A attacks Spirit S (owned by P1);
        -- P1 answers Yes; S's parting shot kills A. Actions._saved_activation
        -- still holds A's activation (combat.lua's _finalize_defeat compares
        -- against the SUB activation -- S, not A -- so it never clears it for
        -- A). Restoring that phantom activation verbatim leaves
        -- Phases._action_attack's `if State.current_activation then` branch
        -- re-entering Phases._prompt_action(), which early-returns silently
        -- because State.units[A] is nil: no prompt, no error, frozen UI.
        it(
            "when the pre-sub-activation unit dies DURING the sub-activation (e.g. the spirit's "
                .. "parting shot kills its own attacker), finish() clears current_activation "
                .. "instead of restoring a phantom activation",
            function()
                make_unit("attacker", "player2", "TestUnit")
                setup_activation("attacker")
                make_unit("spirit", "player1", "Armored Revenant", { health = 12, max_health = 12 })

                Phases._run_granted_ap_action = function(_entry, continue)
                    -- Simulate the spirit's granted action killing the
                    -- ORIGINAL activator (attacker) WHILE the sub-activation
                    -- is live. At this instant State.current_activation
                    -- still names the SPIRIT (the sub-activation), so
                    -- combat.lua's _finalize_defeat comparison
                    -- (current_activation.unit_id == unit_id) does NOT
                    -- match "attacker" and does NOT clear current_activation
                    -- for it -- exactly the desync finish() has to pick up.
                    State.units.attacker = nil
                    continue()
                end

                State._decision_auto_resolver = function(d)
                    if d.type == "last_wail" then
                        return { last_wail = true }
                    end
                    return nil
                end

                local completed = 0
                Combat.apply_damage("spirit", 99, {}, function()
                    completed = completed + 1
                end)

                assert.is_nil(
                    State.current_activation,
                    "must not restore an activation whose unit is dead -- Phases._action_attack's "
                        .. "`else: activation ended, hand off` branch only triggers on a NIL "
                        .. "current_activation"
                )
                assert.is_nil(Actions._saved_activation)
                assert.are.equal(
                    "player2",
                    State.activation_order.last_player,
                    "bookkeeping for the dead activator still records who finished, same as a "
                        .. "normal end_activation / _finalize_defeat would have"
                )
                assert.are.equal(1, completed, "the drain still completes exactly once")
            end
        )

        it(
            "preserves a nil current_activation across the sub-activation "
                .. "(Actions.end_sub_activation does not restore a nil)",
            function()
                make_unit("spirit", "player1", "Armored Revenant", { health = 12, max_health = 12 })
                State.current_activation = nil

                local captured_continue
                Phases._run_granted_ap_action = function(_entry, continue)
                    captured_continue = continue
                end

                State._decision_auto_resolver = function(d)
                    if d.type == "last_wail" then
                        return { last_wail = true }
                    end
                    return nil
                end

                Combat.apply_damage("spirit", 99, {}, function() end)

                assert.is_not_nil(State.current_activation, "sub-activation is live")
                assert.is_nil(Actions._saved_activation, "nothing was active before -- begin_sub_activation saved nil")

                captured_continue()

                -- Actions.end_sub_activation() early-returns false (doing
                -- NOTHING) when _saved_activation is nil -- calling that
                -- helper here would leave the sub-activation live forever.
                -- Restoring unconditionally is what actually clears it.
                assert.is_nil(
                    State.current_activation,
                    "current_activation must be restored to nil, not left holding the sub-activation"
                )
            end
        )

        it("a Last Wail sub-activation already live blocks a nested trigger silently (no second prompt)", function()
            make_unit("spirit1", "player1", "Armored Revenant", { health = 12, max_health = 12 })
            make_unit("spirit2", "player1", "Armored Revenant", { health = 12, max_health = 12 })

            local captured_continue
            Phases._run_granted_ap_action = function(_entry, continue)
                captured_continue = continue
            end

            local last_wail_prompts = 0
            State._decision_auto_resolver = function(d)
                if d.type == "last_wail" then
                    last_wail_prompts = last_wail_prompts + 1
                    return { last_wail = true }
                end
                return nil
            end

            Combat.apply_damage("spirit1", 99, {}, function() end)
            assert.are.equal(1, last_wail_prompts)
            assert.is_true(Legacies._last_wail_active)

            -- spirit2 dies WHILE spirit1's sub-activation is still live --
            -- the nested-call-stack case the guard exists for (the dying
            -- spirit's own granted action defeating a second Spirit ally).
            Combat.apply_damage("spirit2", 99, {}, function() end)
            assert.are.equal(1, last_wail_prompts, "the nested trigger must decline silently -- no second prompt")
            assert.are.equal(0, State.units.spirit2.health, "spirit2's own health is untouched by the decline")

            captured_continue()
            assert.is_false(Legacies._last_wail_active, "the flag clears once the live sub-activation concludes")
        end)

        -- -----------------------------------------------------------------
        -- Real on_lethal_damage continuations channel (combat.lua:516-552).
        -- Combat.apply_damage's 4-arg (async) form is what actually seeds
        -- data.continuations -- these specs exercise the G2 shape and
        -- the S19 double-application hazard end-to-end, not just a bare
        -- Events.fire.
        -- -----------------------------------------------------------------

        it("No: on_damage_dealt fires exactly once and done() fires exactly once, nothing mutated", function()
            make_unit("spirit", "player1", "Armored Revenant", { health = 12, max_health = 12 })

            local dealt_count = 0
            Events.on("on_damage_dealt", function(data)
                if data.target_id == "spirit" then
                    dealt_count = dealt_count + 1
                end
            end)

            State._decision_auto_resolver = function(d)
                if d.type == "last_wail" then
                    return { last_wail = false }
                end
                return nil
            end

            local completed = 0
            Combat.apply_damage("spirit", 99, {}, function()
                completed = completed + 1
            end)

            assert.are.equal(1, dealt_count, "on_damage_dealt must fire exactly once")
            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.are.equal(0, State.units.spirit.health, "health left at the natural clamp, never restored to 1")
            assert.is_nil(Actions._saved_activation)
            assert.is_false(Legacies._last_wail_active)
        end)

        -- Fix round 1, Finding 5: the ORIGINAL version of this spec had its
        -- Phases._run_granted_ap_action stub call continue() immediately,
        -- so it never distinguished "the tail ran because the drain
        -- properly waited for the sub-activation" from "the tail ran
        -- because the handler executed everything inline and the
        -- continuation channel was decorative." Deferring continue() here
        -- (captured, not invoked) and asserting dealt_count/completed are
        -- still 0 right after Combat.apply_damage returns is the actual
        -- proof: reverting legacies.lua's `table.insert(data.continuations,
        -- run)` back to calling `run` directly (bypassing the continuations
        -- channel) would make on_lethal_damage's handler dispatch --
        -- and therefore this whole flow up through _after_lethal -- run
        -- synchronously INSIDE Events.fire("on_lethal_damage", ...), before
        -- combat.lua's own _drain_lethal ever starts, making dealt_count /
        -- completed already 1 at the first assertion below.
        it(
            "Yes: on_damage_dealt and on_complete fire exactly once, STRICTLY AFTER the "
                .. "sub-activation concludes -- not synchronously inline under Combat.apply_damage "
                .. "(S19 double-application shape + the G2 continuation-channel ordering guarantee)",
            function()
                make_unit("spirit", "player1", "Armored Revenant", { health = 12, max_health = 12 })

                local run_calls = 0
                local captured_continue
                Phases._run_granted_ap_action = function(_entry, continue)
                    run_calls = run_calls + 1
                    captured_continue = continue
                    -- Deliberately do NOT call continue() yet -- proving the
                    -- drain is genuinely suspended here (not run to
                    -- completion inline underneath Combat.apply_damage) is
                    -- the point of this spec.
                end

                local dealt_count = 0
                Events.on("on_damage_dealt", function(data)
                    if data.target_id == "spirit" then
                        dealt_count = dealt_count + 1
                    end
                end)

                State._decision_auto_resolver = function(d)
                    if d.type == "last_wail" then
                        return { last_wail = true }
                    end
                    return nil
                end

                local completed = 0
                Combat.apply_damage("spirit", 99, {}, function()
                    completed = completed + 1
                end)

                assert.are.equal(1, run_calls)
                assert.is_not_nil(captured_continue, "sub-activation is live")
                assert.are.equal(0, dealt_count, "on_damage_dealt must NOT fire while the sub-activation is still open")
                assert.are.equal(0, completed, "on_complete must NOT fire while the sub-activation is still open")

                captured_continue()

                assert.are.equal(1, dealt_count, "on_damage_dealt fires once the sub-activation concludes")
                assert.are.equal(1, completed, "on_complete fires once the sub-activation concludes")
                assert.are.equal(0, State.units.spirit.health)
                assert.is_nil(Actions._saved_activation)
                assert.is_false(Legacies._last_wail_active)
            end
        )

        -- Fix round 1, Finding 2: Last Wail is the first caller to run
        -- Phases._run_granted_ap_action as a continuation under an
        -- advance-on-failure drain. Its action_granted_ap_choose prompt
        -- (phases.lua:3091) had no on_refused, so a render failure there
        -- would strand finish() (reachable ONLY from continue(), reachable
        -- ONLY from that decision resolving) forever, with no error
        -- printed. Uses the REAL, unstubbed Phases._run_granted_ap_action so
        -- the nested prompt is genuinely raised, and resolves last_wail's
        -- OWN confirm inline from the render hook -- the same pattern
        -- UI_Decision._show_die_roll's forced-override path already uses in
        -- production (see state.lua's doc comment on State.resolve_decision,
        -- ~line 429: "a hook can resolve decision_data INLINE before
        -- throwing on its way back out").
        it(
            "a refused action_granted_ap_choose prompt raised mid-sub-activation still completes "
                .. "the on_lethal_damage drain exactly once (not zero -- frozen; not twice -- S19)",
            function()
                make_unit("spirit", "player1", "Armored Revenant", { health = 12, max_health = 12 })

                local dealt_count = 0
                Events.on("on_damage_dealt", function(data)
                    if data.target_id == "spirit" then
                        dealt_count = dealt_count + 1
                    end
                end)

                State._on_pending_decision = function(d)
                    if d.type == "last_wail" then
                        State.resolve_decision({ last_wail = true })
                        return
                    end
                    if d.type == "action_granted_ap_choose" then
                        error("UI hook blew up rendering the action_granted_ap_choose prompt")
                    end
                end

                local completed = 0
                Combat.apply_damage("spirit", 99, {}, function()
                    completed = completed + 1
                end)

                assert.are.equal(1, dealt_count, "on_damage_dealt must fire exactly once -- not zero (frozen drain)")
                assert.are.equal(
                    1,
                    completed,
                    "on_complete must fire exactly once -- not twice (S19 double-application)"
                )
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
                assert.is_nil(State.current_activation, "the sub-activation was torn down, not left live")
                assert.is_nil(Actions._saved_activation)
                assert.is_false(Legacies._last_wail_active)
            end
        )

        it("refusal (on_refused) calls done() exactly once and the defeat still completes, with no residue", function()
            make_unit("spirit", "player1", "Armored Revenant", { health = 12, max_health = 12 })

            -- Simulate a UI hook that fails to render this specific decision
            -- (mirrors Death's Whisper's own on_refused spec above and
            -- templates_spec.lua's Persist/Protection/Distract "render
            -- failure" specs) -- State._on_pending_decision is not wired at
            -- all outside main.lua, so this is the only way to exercise the
            -- on_refused contract at the engine level.
            State._on_pending_decision = function(d)
                if d.type == "last_wail" then
                    error("UI hook blew up rendering the last_wail prompt")
                end
            end

            local completed = 0
            Combat.apply_damage("spirit", 99, {}, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "on_complete must fire exactly once")
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
            assert.is_false(State._draining_decision_queue)
            assert.are.equal(0, State.units.spirit.health, "health left at the natural clamp, never restored to 1")
            assert.is_nil(Actions._saved_activation, "no live sub-activation left behind")
            assert.is_false(Legacies._last_wail_active, "re-entrancy flag not left stuck")
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 review), Finding 1: the
        -- fix round 1 spec above (~line 5242) only pins the FIRST prompt a
        -- granted-AP sub-activation can raise (action_granted_ap_choose).
        -- The exact failure scenario the finding names: Spirit S dies, the
        -- owner answers Yes, _run_granted_ap_action shows the granted
        -- panel, and the player picks a TARGETED skill costing <= 2 AP
        -- (Wild Strike here, ap_cost 1, melee-combat target_filter) --
        -- landing on Phases._prompt_granted_ap_skill_target, one level
        -- further down the SAME drain, which had no on_refused at all. Uses
        -- the REAL, unstubbed Phases._run_granted_ap_action so both nested
        -- prompts genuinely raise (same "hook resolves decision_data
        -- inline before throwing on its way out" pattern as the fix round
        -- 1 spec above).
        it(
            "a refused action_granted_ap_skill_target prompt (targeted-skill sub-action) raised "
                .. "mid-sub-activation still completes the on_lethal_damage drain exactly once "
                .. "(not zero -- frozen; not twice -- S19)",
            function()
                make_unit("spirit", "player1", "Armored Revenant", {
                    health = 12,
                    max_health = 12,
                    skills = { { name = "Wild Strike", level = 1 } },
                })
                make_unit(
                    "enemy",
                    "player2",
                    "TestUnit",
                    { position = { x = 0.5, y = 1, z = 0 }, health = 20, max_health = 20 }
                )

                local dealt_count = 0
                Events.on("on_damage_dealt", function(data)
                    if data.target_id == "spirit" then
                        dealt_count = dealt_count + 1
                    end
                end)

                -- The (simulated) player picks Wild Strike once the granted
                -- panel is up; the skill-target prompt that follows fails
                -- to render every time, so on the second pass through the
                -- granted panel (on_refused re-looped back to it) the
                -- player ends the grant instead -- otherwise this would
                -- infinite-loop the way a real player retrying the exact
                -- same doomed prompt would, which is not what this finding
                -- is about.
                local choose_calls = 0
                State._on_pending_decision = function(d)
                    if d.type == "last_wail" then
                        State.resolve_decision({ last_wail = true })
                        return
                    end
                    if d.type == "action_granted_ap_choose" then
                        choose_calls = choose_calls + 1
                        if choose_calls == 1 then
                            State.resolve_decision({ action = "skill", skill_name = "Wild Strike" })
                        else
                            State.resolve_decision("end_granted")
                        end
                        return
                    end
                    if d.type == "action_granted_ap_skill_target" then
                        error("UI hook blew up rendering the action_granted_ap_skill_target prompt")
                    end
                end

                local completed = 0
                Combat.apply_damage("spirit", 99, {}, function()
                    completed = completed + 1
                end)

                assert.are.equal(2, choose_calls, "re-looped back to the granted panel exactly once after the refusal")
                assert.are.equal(1, dealt_count, "on_damage_dealt must fire exactly once -- not zero (frozen drain)")
                assert.are.equal(
                    1,
                    completed,
                    "on_complete must fire exactly once -- not twice (S19 double-application)"
                )
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
                assert.is_nil(State.current_activation, "the sub-activation was torn down, not left live")
                assert.is_nil(Actions._saved_activation)
                assert.is_false(Legacies._last_wail_active)
                assert.are.equal(20, State.units.enemy.health, "the target picker never resolved -- no attack landed")
            end
        )
    end)

    -- =========================================================
    -- 23. Entrap the Mind
    -- =========================================================
    --
    -- S24 Stage 8: the bespoke `entrap_the_mind` decision is gone. The 2 AP
    -- now ride on a `granted_actions` entry driven by the shared
    -- Phases._run_granted_ap_action / action_granted_ap_choose flow, and
    -- "treat it as an ally" is implemented as an owner flip (see the block
    -- comment on Legacies.resolve_entrap_the_mind for why all four of target
    -- painting, friendly-fire validation, who rolls, and WHICH SEAT IS
    -- PROMPTED depend on it).

    describe("Entrap the Mind", function()
        local saved_db

        before_each(function()
            saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["EnemyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
        end)

        after_each(function()
            CARD_DB = saved_db
        end)

        local function stage()
            make_unit("main", "player1", "TestUnit")
            setup_activation("main")
            make_unit("enemy", "player2", "EnemyUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 10,
            })
        end

        it("grants the controlled enemy a 2 AP action on the caster's own activation", function()
            stage()

            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "enemy"))

            -- No bespoke prompt: the spell tail's own _drain_granted_actions
            -- drives the grant, which is the only clobber-free ordering while
            -- the resolver is synchronous.
            assert.is_nil(State.pending_decision)
            assert.are.equal(1, #State.current_activation.granted_actions)
            local entry = State.current_activation.granted_actions[1]
            assert.are.equal("enemy", entry.unit_id)
            assert.are.equal("ap_action", entry.action)
            assert.are.equal(2, entry.ap_budget)
        end)

        it("uses NO sub-activation, so the single _saved_activation slot is never touched", function()
            -- Gotcha (A): begin_sub_activation stores current_activation into a
            -- single slot and end_sub_activation refuses to restore a nil, so
            -- the old path could leave the engine permanently controlling the
            -- opponent's unit, and nesting inside Last Wail lost the outer
            -- activation for good. Not patched — removed.
            stage()

            Legacies.resolve_entrap_the_mind("player1", "enemy")

            assert.is_nil(Actions._saved_activation)
            assert.are.equal("main", State.current_activation.unit_id)
            assert.is_nil(State.current_activation.is_sub_activation)
        end)

        it("flips control to the caster so the shared granted flow aims and prompts correctly", function()
            stage()

            Legacies.resolve_entrap_the_mind("player1", "enemy")

            assert.are.equal(
                "player1",
                State.units["enemy"].owner,
                "without the flip _run_granted_ap_action prompts the OPPONENT (player_key = ally.owner) "
                    .. "and paints the caster's own army as targets"
            )
        end)

        it("returns control to the true owner at activation end", function()
            stage()

            Legacies.resolve_entrap_the_mind("player1", "enemy")
            Events.fire("on_activation_end", { unit_id = "main" })

            assert.are.equal("player2", State.units["enemy"].owner)
        end)

        it("returns control BEFORE the defeat pipeline snapshots the owner", function()
            -- Combat.process_defeat reads unit.owner once at entry
            -- (combat.lua:726) and files the card, mastery, husk and standee
            -- off that snapshot. A retaliation / hazard kill during the
            -- controlled action would otherwise put the opponent's unit into
            -- the CASTER's discard pile, permanently.
            stage()
            Legacies.resolve_entrap_the_mind("player1", "enemy")
            assert.are.equal("player1", State.units["enemy"].owner)

            Combat.apply_damage("enemy", 99, { source = "spell" }, function() end)
            assert.are.equal(
                "player2",
                State.units["enemy"].owner,
                "on_lethal_damage fires before any defeat processing — last chance to hand it back"
            )
            Combat.process_defeat("enemy", nil, function() end)

            local found = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "EnemyUnit" then
                    found = true
                end
            end
            assert.is_true(found, "the card belongs in its OWNER's discard pile")
            assert.are.equal(0, #State.players.player1.discard)
        end)

        it("drives the 2 AP itself and hands control back when given a CPS continuation", function()
            -- The one-line spells.lua follow-up named in the block comment:
            -- once the resolver threads resolver_done, control returns the
            -- instant the granted action finishes rather than at activation
            -- end.
            stage()
            State._decision_auto_resolver = nil
            State.pending_decision = nil

            local done_calls = 0
            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "enemy", function()
                done_calls = done_calls + 1
            end))

            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
            assert.are.equal(
                "player1",
                State.pending_decision.player_key,
                "the CASTER drives the entrapped unit, not its owner"
            )
            assert.are.equal(0, done_calls)

            State.resolve_decision("end_granted")

            assert.are.equal(1, done_calls, "the CPS continuation must fire exactly once")
            assert.are.equal("player2", State.units["enemy"].owner, "control returns as soon as the grant is done")
        end)

        it("rejects Seeker targets", function()
            CARD_DB["EnemySeeker"] = { card_type = "seeker", rank = "seeker", echo_cost = 0 }

            make_unit("seeker", "player2", "EnemySeeker")

            local result = Legacies.resolve_entrap_the_mind("player1", "seeker")
            assert.is_false(result)
        end)

        it("rejects a unit the caster already owns", function()
            make_unit("main", "player1", "TestUnit")
            setup_activation("main")
            make_unit("own", "player1", "EnemyUnit")

            assert.is_false(Legacies.resolve_entrap_the_mind("player1", "own"))
            assert.are.equal(0, #State.current_activation.granted_actions)
        end)

        it("refuses when no activation is in progress rather than inventing one", function()
            State.current_activation = nil
            make_unit("enemy", "player2", "EnemyUnit")

            assert.is_false(Legacies.resolve_entrap_the_mind("player1", "enemy"))
            assert.are.equal("player2", State.units["enemy"].owner)
            assert.is_nil(Actions._saved_activation)
        end)
    end)

    -- =========================================================
    -- Phase 2H-37 — on-load relic-name legacy registration
    -- =========================================================
    -- equip_attachment auto-invokes Legacies._handlers[name] when a relic is
    -- equipped during play. But when a save loads with the relic already in
    -- unit.attachments, no equip_attachment call fires — so the handler is
    -- never registered, and the relic's event listener (Everkeep's
    -- on_activation_start, Tempest's on_attack_resolved) is missing.
    -- rehydrate_after_load must close that gap.
    describe("rehydrate_after_load — relic-name legacy handlers", function()
        -- Everkeep Reliquary's rehydrate test was removed in Phase 2H-37 when
        -- Everkeep became an active relic (ActiveRelics.get_available) — it
        -- no longer subscribes to on_activation_start, so there's nothing
        -- to rehydrate. Tempest Scepter still legitimately tests this path
        -- below.

        it("re-invokes Tempest Scepter handler for already-equipped relic", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Tempest Scepter"] = { card_type = "relic", echo_cost = 0, skills = {} }

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = { "Tempest Scepter" },
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            make_unit("path_unit", "player2", "TestUnit", {
                position = { x = 5, y = 0, z = 0 },
                health = 20,
            })
            make_unit("target", "player2", "TestUnit", {
                position = { x = 10, y = 0, z = 0 },
                health = 20,
            })
            Events.reset()
            EffectRegistry.reset()

            -- Sanity: without rehydrate, the LoS-path handler is silent.
            Combat._die_override = 15
            Combat._die_override_persist = true
            Events.fire("on_attack_resolved", {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "ranged",
                result = { damage = 6, result_type = "hit" },
            })
            assert.are.equal(20, State.units.path_unit.health, "handler should be dormant before rehydrate")

            -- Rehydrate.
            EffectRegistry.rehydrate_after_load()

            Events.fire("on_attack_resolved", {
                attacker_id = "attacker",
                target_id = "target",
                attack_type = "ranged",
                result = { damage = 6, result_type = "hit" },
            })
            assert.is_true(State.units.path_unit.health < 20, "rehydrate must re-register Tempest handler")

            Combat._die_override_persist = false
            CARD_DB = saved_db
        end)

        it("does not double-register if equip_attachment already fired this session", function()
            local saved_db = CARD_DB
            CARD_DB = CARD_DB or {}
            CARD_DB["Tempest Scepter"] = { card_type = "relic", echo_cost = 0, skills = {} }

            make_unit("attacker", "player1", "TestUnit", {
                position = { x = 0, y = 0, z = 0 },
                attachments = {},
                stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
            })
            EffectRegistry.equip_attachment("attacker", "Tempest Scepter")

            -- Capture handler count after equip — this is the single-listener
            -- baseline. rehydrate after equip MUST NOT add a duplicate.
            local source_id = "legacy:tempest_scepter:player1"
            assert.is_truthy(Events._handlers_by_source[source_id], "equip should have registered the handler")

            EffectRegistry.rehydrate_after_load()

            local listener_count = 0
            for _, h in ipairs(Events._handlers["on_attack_resolved"] or {}) do
                if h.source_id == source_id then
                    listener_count = listener_count + 1
                end
            end
            assert.are.equal(1, listener_count, "rehydrate must not double-register relic handler")

            CARD_DB = saved_db
        end)
    end)

    -- =========================================================
    -- Damage channel — reactive saves on the legacy attack paths
    -- =========================================================
    -- Combat.apply_damage seeds `payload.continuations` ONLY when the caller
    -- supplies an on_complete (`async_ok = on_complete ~= nil`, combat.lua:397).
    -- That table is the channel the defer-pattern reactive skills (Persist /
    -- Protection / Distract) suspend on: a 3-arg call leaves it nil and every
    -- one of those handlers early-returns, so the prompt is NEVER raised. No
    -- error, no warning — indistinguishable from "the defender declined".
    --
    -- The exact same bug shipped twice already (Actions._resolve_free_attack in
    -- S21, Actions.execute_granted_ap_action in S23) and both times a human at
    -- the table found it, not the spec suite — because the specs asserted that
    -- the ACTION resolved, never that the REACTION was reachable. So these
    -- specs assert the reaction: the `persist` decision must actually land in
    -- State.pending_decision, and the path must suspend there.
    --
    -- Damage is exactly lethal in every scenario below, so Persist is the only
    -- thing standing between the defender and defeat. The Persist bearer is
    -- never the active unit — begin_activation exhausts at activation START
    -- (actions.lua:139) and Persist costs an exhaust.
    describe("damage channel — legacy attack paths raise the defender's Persist", function()
        local saved_hook

        before_each(function()
            saved_hook = State._on_pending_decision
            State._on_pending_decision = nil
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            Actions._saved_activation = nil
        end)

        after_each(function()
            State._on_pending_decision = saved_hook
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            State.current_activation = nil
            Actions._saved_activation = nil
            Combat._die_override = nil
            Combat._die_override_persist = false
        end)

        ---acc 5 + die 18 = 23 vs def 3 → hit → pow_hit 10 damage, i.e. exactly
        ---the defender's full 10 HP.
        ---@return table
        local function heavy_attacker_stats()
            return { hp = 10, acc = 5, def = 3, spd = 4, pow = "10/2", rng = 0 }
        end

        ---@return table
        local function fragile_defender_stats()
            return { hp = 10, acc = 0, def = 3, spd = 4, pow = "2/1", rng = 0 }
        end

        ---make_unit + skill registration, so a `skills` entry actually gets an
        ---Events handler rather than sitting inert in State.units[id].skills.
        ---@param id string
        ---@param owner string
        ---@param card_name string
        ---@param opts table|nil
        local function make_reactive_unit(id, owner, card_name, opts)
            local u = make_unit(id, owner, card_name, opts)
            EffectRegistry.register_unit_skills(id)
            return u
        end

        ---Install a `_on_pending_decision` hook that throws for the die_roll
        ---prompt only — mirrors main.lua's wired hook failing in live TTS (e.g.
        ---a stale-userdata access). set_pending_decision then clears the slot
        ---and invokes the decision's `on_refused` (state.lua:440). Captures the
        ---die_roll decision on the way past so the spec can assert the refusal
        ---branch is actually wired, not merely that nothing blew up.
        ---@return table captured {decision = table|nil}
        local function fail_die_roll_render()
            local captured = {}
            State._on_pending_decision = function(d)
                if d.type == "die_roll" then
                    captured.decision = d
                    error("simulated HUD render failure")
                end
            end
            return captured
        end

        ---Swap printToAll for a recorder. Every callback-terminal refusal owes
        ---the player exactly one line naming the effect: the residue cleanup
        ---varies per site (Divine Retribution has none at all), so a spec that
        ---pins only residue is satisfied by an EMPTY on_refused and proves
        ---nothing about the code it is supposedly covering.
        ---@return table msgs
        ---@return function restore
        local function capture_prints()
            local msgs = {}
            local saved = _G.printToAll
            _G.printToAll = function(m)
                table.insert(msgs, m)
            end
            return msgs, function()
                _G.printToAll = saved
            end
        end

        ---@param msgs table
        ---@param needle string
        ---@return number
        local function count_beacons(msgs, needle)
            local n = 0
            for _, m in ipairs(msgs) do
                if type(m) == "string" and m:find(needle, 1, true) then
                    n = n + 1
                end
            end
            return n
        end

        -- =====================================================
        -- Divine Retribution — free retaliation-style attack
        -- =====================================================
        describe("Divine Retribution", function()
            before_each(function()
                Legacies.register("player1", "Divine Retribution")
            end)

            ---The punished attacker (dr_enemy) is the Persist bearer: it is the
            ---target of the free attack and is not activating, so it still has
            ---an exhaust to spend. dr_victim is the ally whose damage was
            ---prevented and therefore the ally that swings ("that ally may
            ---perform an attack against that enemy"), so it carries the heavy
            ---stats and stands next to the enemy. dr_ally sits 20" away as a
            ---decoy: it is the unit the pre-sweep handler would have picked,
            ---and it can reach nothing.
            local function setup()
                make_unit("dr_victim", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = heavy_attacker_stats(),
                })
                make_unit("dr_ally", "player1", "TestUnit", {
                    position = { x = 20, y = 0, z = 0 },
                    stats = fragile_defender_stats(),
                })
                make_reactive_unit("dr_enemy", "player2", "TestUnit", {
                    position = { x = 0.5, y = 0, z = 0 },
                    stats = fragile_defender_stats(),
                    skills = { { name = "Persist", level = 1 } },
                })
            end

            it("lets the defender's Persist fire against the free attack", function()
                Combat._die_override = 18
                setup()

                Events.fire("on_damage_prevented", {
                    target_id = "dr_victim",
                    original_amount = 5,
                    source = "attack",
                    source_unit_id = "dr_enemy",
                })

                assert.is_not_nil(State.pending_decision)
                assert.are.equal("divine_retribution", State.pending_decision.type)
                assert.are.equal(
                    "dr_victim",
                    State.pending_decision.context.retaliator_id,
                    "the ally whose damage was prevented is the one that attacks"
                )
                State.resolve_decision({ attack = true })

                assert.is_not_nil(State.pending_decision, "a 3-arg apply_damage leaves payload.continuations nil")
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal(
                    10,
                    State.units["dr_enemy"].health,
                    "the free attack must suspend BEFORE damage lands, not after"
                )

                State.resolve_decision({ persist = true })

                assert.is_not_nil(State.units["dr_enemy"], "Persist must keep the bearer alive")
                assert.are.equal(1, State.units["dr_enemy"].health)
                assert.is_true(State.units["dr_enemy"].exhausted)
            end)

            -- This site is the one with NO residue to unwind (nothing is
            -- tracked, spent or budgeted between answering the
            -- divine_retribution prompt and the roll), so the no-residue
            -- assertions below hold identically with on_refused deleted — they
            -- pin the absence of a bug this site never had. What the refusal
            -- branch actually contributes here is the player-visible beacon:
            -- the player answered "yes, retaliate" and would otherwise see
            -- nothing at all, indistinguishable from the free attack missing or
            -- from never having been offered. Assert that, or this spec is
            -- green against an empty function.
            it("reports the lost free attack and leaves no residue when the die prompt cannot be rendered", function()
                setup()
                local captured = fail_die_roll_render()
                local msgs, restore_print = capture_prints()

                Events.fire("on_damage_prevented", {
                    target_id = "dr_victim",
                    original_amount = 5,
                    source = "attack",
                    source_unit_id = "dr_enemy",
                })
                State.resolve_decision({ attack = true })

                restore_print()
                State._on_pending_decision = nil

                assert.is_not_nil(captured.decision, "the die prompt must have been attempted")
                assert.is_function(
                    captured.decision.on_refused,
                    "callback is the ONLY terminal on this path, so the refusal branch must be wired"
                )
                assert.are.equal(
                    1,
                    count_beacons(msgs, "Divine Retribution: die roll could not be prompted"),
                    "a silently lost free attack is indistinguishable from one that was never offered — "
                        .. "the refusal must say so exactly once"
                )
                assert.is_nil(State.pending_decision, "the unrenderable prompt must not stay slotted")
                assert.are.equal(10, State.units["dr_enemy"].health, "no roll happened, so no attack happened")
                assert.is_false(State.units["dr_enemy"].exhausted, "no reaction was offered, so nothing was spent")
                assert.is_false(
                    State.units["dr_victim"].exhausted,
                    "the retaliator must not be charged for a lost roll"
                )
            end)
        end)

        -- =====================================================
        -- Dreadful Command — granted free attack
        -- =====================================================
        describe("Dreadful Command", function()
            local saved_db

            before_each(function()
                Legacies.register("player1", "Dreadful Command")
                saved_db = CARD_DB
                CARD_DB = CARD_DB or {}
                -- Real CARD_DB shape (G5): Fallen is a SUBTYPE; the faction is
                -- "Legion of the Fallen".
                CARD_DB["FallenAlly"] = {
                    card_type = "unit",
                    rank = "basic",
                    faction = "Legion of the Fallen",
                    subtypes = { "Fallen" },
                    echo_cost = 2,
                }
                Spells.DEFINITIONS["Twin Flames"] = Spells.DEFINITIONS["Twin Flames"]
                    or {
                        spell_type = "channel",
                        echo_cost = 2,
                        effect = "multi_damage",
                        damage = 2,
                        max_targets = 2,
                        target_filter = "enemies",
                    }
            end)

            after_each(function()
                CARD_DB = saved_db
            end)

            ---dc_main is the activating unit; dc_ally is the granted Fallen
            ---ally; dc_tgt is the Persist bearer it attacks.
            local function setup()
                make_unit("dc_main", "player1", "TestUnit")
                setup_activation("dc_main")
                make_unit("dc_ally", "player1", "FallenAlly", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = heavy_attacker_stats(),
                })
                make_reactive_unit("dc_tgt", "player2", "TestUnit", {
                    position = { x = 0.5, y = 0, z = 0 },
                    stats = fragile_defender_stats(),
                    skills = { { name = "Persist", level = 1 } },
                })
            end

            local function fire_damage_spell()
                Events.fire("on_spell_resolved", {
                    player_key = "player1",
                    card_name = "Twin Flames",
                    card_type = "channel",
                    targets = {},
                    cancelled = false,
                })
            end

            -- S24 Stage 8: the ally pick hands off to the shared
            -- granted-action flow, so the attack itself is
            -- Actions.execute_granted_attack -> _resolve_free_attack, which
            -- already threads the 4-arg apply_damage the defender reacts to.
            it("lets the defender's Persist fire against the granted attack", function()
                Combat._die_override = 18
                setup()

                fire_damage_spell()

                assert.is_not_nil(State.pending_decision)
                assert.are.equal("dreadful_command", State.pending_decision.type)
                assert.are.same({ "dc_ally" }, State.pending_decision.context.eligible)
                State.resolve_decision({ card_name = "dc_ally" })

                assert.is_not_nil(State.pending_decision, "the pick must hand off, not resolve the action itself")
                assert.are.equal("action_granted_choose", State.pending_decision.type)
                assert.are.equal("dc_ally", State.pending_decision.context.unit_id)
                State.resolve_decision({ target_id = "dc_tgt", attack_type = "melee" })

                assert.is_not_nil(State.pending_decision, "a 3-arg apply_damage leaves payload.continuations nil")
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal(
                    10,
                    State.units["dc_tgt"].health,
                    "the granted attack must suspend BEFORE damage lands, not after"
                )

                State.resolve_decision({ persist = true })

                assert.is_not_nil(State.units["dc_tgt"], "Persist must keep the bearer alive")
                assert.are.equal(1, State.units["dc_tgt"].health)
                assert.is_true(State.units["dc_tgt"].exhausted)
            end)

            -- The old handler marked the ally used BEFORE the prompt and only
            -- unwound it on a die-render refusal. Declining the granted action
            -- is the far more common way for the offer to come to nothing.
            it("gives the once-per-activation grant back when the granted action is declined", function()
                setup()

                fire_damage_spell()
                assert.are.equal("dreadful_command", State.pending_decision.type)
                State.resolve_decision({ card_name = "dc_ally" })

                assert.are.equal("action_granted_choose", State.pending_decision.type)
                assert.is_true(State.current_activation._dreadful_command_used["dc_ally"])
                State.resolve_decision("decline")

                assert.is_nil(
                    State.current_activation._dreadful_command_used["dc_ally"],
                    "an ally that was offered and declined has not used its once-per-activation action"
                )
                assert.are.equal(10, State.units["dc_tgt"].health, "no attack happened")

                -- The chain-back correctly re-raised the ACTIVE unit's action
                -- menu (nothing else was going to). Clear it so the next fire
                -- can promote.
                assert.are.equal("action_choose_action", State.pending_decision.type)
                State.clear_pending_decision()

                fire_damage_spell()
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("dreadful_command", State.pending_decision.type)
                assert.are.same({ "dc_ally" }, State.pending_decision.context.eligible)
            end)

            it("burns nothing when the ally pick itself cannot be rendered", function()
                setup()
                local raised = nil
                State._on_pending_decision = function(d)
                    if d.type == "dreadful_command" then
                        raised = d
                        error("simulated HUD render failure")
                    end
                end

                fire_damage_spell()
                State._on_pending_decision = nil

                assert.is_not_nil(raised, "the prompt must have been attempted")
                assert.is_function(
                    raised.on_refused,
                    "an unrenderable pick must complete cleanly, not strand the reaction"
                )
                assert.is_nil(State.pending_decision, "the unrenderable prompt must not stay slotted")
                assert.are.equal(0, #State._decision_queue)
                assert.is_nil(
                    State.current_activation._dreadful_command_used["dc_ally"],
                    "nothing was granted, so nothing is spent"
                )
                assert.are.equal(0, #State.current_activation.granted_actions)
            end)
        end)

        -- =====================================================
        -- Tempest Scepter — per-path-unit ranged attacks
        -- =====================================================
        -- Each path unit gets its OWN resolved ranged attack, one at a time —
        -- a sequence of single-target attacks, NOT splash, so the "area damage
        -- stays bare" ruling does not apply here.
        describe("Tempest Scepter", function()
            local saved_db

            before_each(function()
                saved_db = CARD_DB
                CARD_DB = CARD_DB or {}
                CARD_DB["Tempest Scepter"] = { card_type = "relic", echo_cost = 0, skills = {} }
                Legacies.register("player1", "Tempest Scepter")
            end)

            after_each(function()
                CARD_DB = saved_db
            end)

            it("raises Persist for a path unit and still finishes every other path attack", function()
                Combat._die_override = 18
                Combat._die_override_persist = true

                make_unit("ts_atk", "player1", "TestUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    attachments = { "Tempest Scepter" },
                    stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "10/2", rng = 12 },
                })
                make_reactive_unit("ts_persist", "player2", "TestUnit", {
                    position = { x = 3, y = 0, z = 0 },
                    stats = fragile_defender_stats(),
                    skills = { { name = "Persist", level = 1 } },
                })
                make_unit("ts_other", "player2", "TestUnit", {
                    position = { x = 6, y = 0, z = 0 },
                    health = 20,
                    max_health = 20,
                    stats = { hp = 20, acc = 0, def = 3, spd = 4, pow = "2/1", rng = 0 },
                })
                make_unit("ts_target", "player2", "TestUnit", {
                    position = { x = 10, y = 0, z = 0 },
                    health = 20,
                    max_health = 20,
                })

                -- Fire the way the real attack paths do: with a continuations
                -- table, so path_drain is queued rather than run inline and the
                -- spec owns its done().
                local attack_event = {
                    attacker_id = "ts_atk",
                    target_id = "ts_target",
                    attack_type = "ranged",
                    result = { damage = 6, result_type = "hit" },
                    continuations = {},
                }
                Events.fire("on_attack_resolved", attack_event)
                assert.are.equal(1, #attack_event.continuations, "Tempest must queue its path drain")

                local drained = 0
                attack_event.continuations[1](function()
                    drained = drained + 1
                end)

                assert.is_not_nil(State.pending_decision, "a 3-arg apply_damage leaves payload.continuations nil")
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal(0, drained, "the path sequence must suspend until the Persist prompt resolves")
                assert.are.equal(10, State.units["ts_persist"].health, "damage must wait for the reaction")

                State.resolve_decision({ persist = true })

                assert.is_not_nil(State.units["ts_persist"], "Persist must keep the bearer alive")
                assert.are.equal(1, State.units["ts_persist"].health)
                assert.is_true(State.units["ts_persist"].exhausted)
                -- Per-target sequencing intact: the OTHER path unit still gets
                -- its own attack once the reaction resolves, and path_drain's
                -- done() fires exactly once (0 = stalled, 2 = the tail re-ran).
                assert.is_true(
                    State.units["ts_other"].health < 20,
                    "every path target must still get its own attack after the reaction resolves; got HP="
                        .. tostring(State.units["ts_other"].health)
                )
                assert.are.equal(1, drained, "path_drain's done() must fire exactly once")

                Combat._die_override_persist = false
            end)
        end)

        -- =====================================================
        -- Entrap the Mind — controlled enemy's attack
        -- =====================================================
        -- S24 Stage 8: the controlled unit's action now runs through the
        -- shared granted-AP machinery, so the 4-arg Combat.apply_damage that
        -- Persist needs comes for free (Actions.execute_granted_ap_action
        -- :1499) instead of having to be threaded by hand — and so does the
        -- die-roll on_refused (actions.lua:1525). These specs drive the flow
        -- the way the spell tail does: resolver, then
        -- Phases._drain_granted_actions.
        describe("Entrap the Mind", function()
            local saved_db

            before_each(function()
                saved_db = CARD_DB
                CARD_DB = CARD_DB or {}
                CARD_DB["EnemyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            end)

            after_each(function()
                CARD_DB = saved_db
            end)

            ---etm_ctrl is the entrapped (controlled) enemy; etm_victim is the
            ---unit it is made to attack and the Persist bearer. Both start as
            ---player2's; the owner flip makes etm_victim a legal target for
            ---etm_ctrl (Combat.validate_melee_attack refuses friendly fire, so
            ---WITHOUT the flip the controlled unit could not strike its former
            ---allies at all). etm_victim is never the active unit, so it still
            ---has an exhaust to spend on Persist.
            local function setup()
                make_unit("etm_main", "player1", "TestUnit")
                setup_activation("etm_main")
                make_unit("etm_ctrl", "player2", "EnemyUnit", {
                    position = { x = 0, y = 0, z = 0 },
                    stats = heavy_attacker_stats(),
                })
                make_reactive_unit("etm_victim", "player2", "TestUnit", {
                    position = { x = 0.5, y = 0, z = 0 },
                    stats = fragile_defender_stats(),
                    skills = { { name = "Persist", level = 1 } },
                })
            end

            ---What Phases._action_spell's tail does once the resolver returns
            ---(phases.lua:1545): drain the grants, then re-prompt.
            ---@return table state {tail_ran = boolean}
            local function run_spell_tail()
                local state = { tail_ran = false }
                Phases._drain_granted_actions(function()
                    state.tail_ran = true
                end)
                return state
            end

            it("lets the victim's Persist fire against the controlled enemy's attack", function()
                Combat._die_override = 18
                setup()

                assert.is_true(Legacies.resolve_entrap_the_mind("player1", "etm_ctrl"))
                -- The resolver raises nothing: the spell tail owns the drive.
                assert.is_nil(State.pending_decision)

                local tail = run_spell_tail()

                assert.is_not_nil(State.pending_decision)
                assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key, "the caster drives it")
                local painted = {}
                for _, t in ipairs(State.pending_decision.context.targets) do
                    painted[t.unit_id] = true
                end
                assert.is_true(
                    painted["etm_victim"],
                    "treat-as-ally means the controlled unit is aimed at its OWN side, not the caster's"
                )
                assert.is_false(tail.tail_ran, "the spell tail must wait for the granted action")

                State.resolve_decision({ target_id = "etm_victim", attack_type = "melee" })

                assert.is_not_nil(State.pending_decision, "the reaction window must be live")
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal(
                    10,
                    State.units["etm_victim"].health,
                    "the controlled attack must suspend BEFORE damage lands, not after"
                )

                State.resolve_decision({ persist = true })

                assert.is_not_nil(State.units["etm_victim"], "Persist must keep the bearer alive")
                assert.are.equal(1, State.units["etm_victim"].health)
                assert.is_true(State.units["etm_victim"].exhausted)
                -- S86 (owner ruling): Entrap is a 2 AP budget -- the 1 AP attack
                -- leaves 1 AP, so the grant re-prompts; the caster ends it.
                assert.is_false(tail.tail_ran, "1 AP left: the spell tail still waits")
                assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
                assert.are.equal(1, State.pending_decision.context.ap_budget)
                State.resolve_decision("end_granted")
                assert.is_true(tail.tail_ran, "the spell tail resumes once the grant is spent")
                assert.are.equal("etm_main", State.current_activation.unit_id)
                assert.is_nil(Actions._saved_activation, "no sub-activation is ever opened on this path")

                Events.fire("on_activation_end", { unit_id = "etm_main" })
                assert.are.equal("player2", State.units["etm_ctrl"].owner, "control goes back to its owner")
            end)

            it("reports the lost attack and refunds the grant when the die prompt cannot be rendered", function()
                setup()
                assert.is_true(Legacies.resolve_entrap_the_mind("player1", "etm_ctrl"))
                local entry = State.current_activation.granted_actions[1]
                run_spell_tail()
                assert.are.equal("action_granted_ap_choose", State.pending_decision.type)

                local captured = fail_die_roll_render()
                local msgs, restore_print = capture_prints()

                State.resolve_decision({ target_id = "etm_victim", attack_type = "melee" })

                restore_print()
                State._on_pending_decision = nil

                assert.is_not_nil(captured.decision, "the die prompt must have been attempted")
                assert.is_function(
                    captured.decision.on_refused,
                    "the shared granted-attack path already wires this — Entrap inherits it rather than "
                        .. "carrying its own copy"
                )
                assert.are.equal(
                    1,
                    count_beacons(msgs, "Granted attack: die roll could not be prompted"),
                    "a silently cancelled action is indistinguishable from having declined it"
                )
                assert.are.equal(10, State.units["etm_victim"].health, "no roll happened, so no attack happened")
                assert.is_false(State.units["etm_victim"].exhausted, "no reaction was offered, so nothing was spent")
                assert.are.equal(2, entry.ap_budget, "the grant is refunded")
                assert.is_false(entry.consumed)
                assert.is_nil(Actions._saved_activation, "no half-open sub-activation may be left behind")
                -- The loop re-prompts rather than evaporating the grant.
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
            end)

            it("promotes a decision queued behind the die prompt into the CASTER's own activation", function()
                -- The pre-Stage-8 shape opened a sub-activation for the
                -- controlled enemy, so anything the refusal path's own
                -- _drain_decision_queue() promoted (state.lua:457) landed while
                -- State.current_activation still named an opponent's unit.
                -- There is no sub-activation any more, so this is now true by
                -- construction — pinned so it stays that way.
                setup()
                Legacies.resolve_entrap_the_mind("player1", "etm_ctrl")
                run_spell_tail()

                local promoted = { count = 0 }
                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("simulated HUD render failure")
                    elseif d.type == "spec_queued_probe" then
                        local act = State.current_activation
                        promoted.count = promoted.count + 1
                        promoted.unit_id = act and act.unit_id
                        promoted.is_sub_activation = act and act.is_sub_activation
                    end
                end

                -- Queued while the granted prompt owns the slot, so it cannot
                -- promote until some later drain — the first one to run is the
                -- die-roll refusal's own.
                State.enqueue_decision({
                    type = "spec_queued_probe",
                    player_key = "player1",
                    callback = function() end,
                })
                assert.are.equal(1, #State._decision_queue, "the probe must still be queued, not promoted")

                State.resolve_decision({ target_id = "etm_victim", attack_type = "melee" })

                -- The refusal's own _drain_decision_queue() (state.lua:457)
                -- finds the slot already re-taken: the granted loop's
                -- on_refused re-prompts the sub-activation before the drain
                -- runs, so the probe correctly stays queued rather than being
                -- promoted over a live prompt.
                assert.are.equal(0, promoted.count)
                assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
                assert.is_nil(Actions._saved_activation, "no half-open sub-activation may be left behind")

                -- End the grant; NOW the queue drains.
                State.resolve_decision("end_granted")

                State._on_pending_decision = nil

                assert.are.equal(1, promoted.count, "the queued decision must be promoted exactly once")
                assert.are.equal(
                    "etm_main",
                    promoted.unit_id,
                    "it must never be promoted into a sub-activation belonging to the opponent's unit"
                )
                assert.is_nil(promoted.is_sub_activation)
                assert.is_nil(Actions._saved_activation, "no half-open sub-activation may be left behind")
            end)
        end)
    end)

    -- =========================================================
    -- S41 / CA-49: the four legacy deck exits, and their physical mirrors.
    --
    -- 🔴 WHY THIS BLOCK CARRIES ITS OWN DECK FIXTURE. Every other describe in
    -- this file is headless on purpose: it never requires "bridge", and three
    -- of its blocks nil `_G.Bridge` out defensively because a prior spec file
    -- can leave it pointing at the real module. A headless spec can assert that
    -- a card moved in `State.players[pk].deck`; it cannot assert that the card
    -- on the TABLE moved, which is the whole of CA-49.
    --
    -- ⚠️ `require("bridge")` CANNOT GO AT THE TOP OF THIS FILE, and this was
    -- MEASURED rather than assumed: adding it reddens three Warding Insight
    -- tests, whose deck mirror silently no-ops while `_G.Bridge` is nil and
    -- really reorders the deck once it is not. So the module is loaded per test
    -- here and `_G.Bridge` is put back afterwards.
    --
    -- The fixture is a LOCAL COPY of `install_collapsing_deck` from
    -- spec/s37_deck_mirror_spec.lua -- spec files cannot import one another, so
    -- the mechanisms are duplicated rather than shared. It is deliberately the
    -- COLLAPSING variant: a two-card deck is the shape Ark's Vision and Chaotic
    -- Impulse reach together (the second take crosses the collapse in the same
    -- frame as the first), and a box that never collapses cannot produce it.
    -- Every behaviour it models is live-measured -- see that file's block
    -- comment and .superpowers/sdd/s41-ca47-ca49/e0-measurements.md. Added here
    -- and absent there: `putObject`, which Chaotic Impulse's play branch needs
    -- for the two exits that put the card back in the box.
    --
    -- ⚠️ IT MODELS COLLAPSE SHAPE (ii) ONLY, DELIBERATELY. There is no
    -- `next_frame()` here and no `dead` flag: once the box has collapsed,
    -- `Bridge._resolve_deck` answers the DYING zero-row wrapper for ever. Shape
    -- (i) -- `_resolve_deck` answering nil a frame later -- is covered in
    -- spec/s37_deck_mirror_spec.lua, which owns the frame boundary and the
    -- honest smooth-move model, and no handler here needs to stand on the far
    -- side of it. The `dead` field used to be declared and read on two branches
    -- that nothing could ever set, which read as coverage this file does not
    -- have.
    -- =========================================================

    describe("S41 CA-49: the legacy deck exits move the real card", function()
        local COLLAPSE_HOME = { x = 17, y = 0.98, z = -13 }
        -- DISCARD_POSITIONS.player1 in bridge.lua. BOTH piles lie face-UP: the
        -- {0,180,0} below is YAW (z = 0), not a flip.
        local DISCARD_HOME = { x = 20, z = -13 }

        local world, card_rows, collapsing, deck, shuffles, lines
        local saved_bridge, bridge_was_absent
        local saved_resolve, saved_get_guid, saved_get_all, saved_print

        ---A card on the table whose position actually FOLLOWS the moves made on
        ---it, so "it left the deck home" and "it landed on the discard pile" are
        ---both measurable rather than assumed.
        ---@param guid string
        ---@param name string
        ---@param pos table {x=,y=,z=}
        ---@return table
        local function moving_card(guid, name, pos)
            local calls = {}
            local at = { x = pos.x, y = pos.y, z = pos.z }
            local function move_to(q)
                at = { x = q.x or at.x, y = q.y or at.y, z = q.z or at.z }
            end
            local obj = _tts_mock.make_object({
                guid = guid,
                type = "Card",
                getName = function()
                    return name
                end,
                getPosition = function()
                    return { x = at.x, y = at.y, z = at.z }
                end,
                setLock = function(v)
                    table.insert(calls, { name = "setLock", arg = v })
                end,
                setPosition = function(q)
                    table.insert(calls, { name = "setPosition", arg = q })
                    move_to(q)
                end,
                setPositionSmooth = function(q)
                    table.insert(calls, { name = "setPositionSmooth", arg = q })
                    move_to(q)
                end,
                setRotation = function(r)
                    table.insert(calls, { name = "setRotation", arg = r })
                end,
            })
            obj._calls = calls
            card_rows[guid] = name
            world[guid] = obj
            return obj
        end

        ---The argument of the LAST call of `call_name` made on `obj`, or nil.
        ---@param obj table|nil a moving_card
        ---@param call_name string
        ---@return table|nil
        local function last_call(obj, call_name)
            local found = nil
            for _, c in ipairs((obj and obj._calls) or {}) do
                if c.name == call_name then
                    found = c.arg
                end
            end
            return found
        end

        ---@param names string[]
        ---@return table deck, table state
        local function collapsing_deck(names)
            local contained = {}
            for i, n in ipairs(names) do
                table.insert(contained, { Nickname = n, GUID = string.format("cdk%03d", i) })
            end
            -- No `dead` flag and no `next_frame()` here: see the block comment
            -- above. This copy models collapse shape (ii) only.
            local state = { dying = false, lone = nil }
            state.dying_deck = _tts_mock.make_object({
                guid = "s41_dying_deck",
                type = "Deck",
                _contained_objects = {},
                getQuantity = function()
                    return 0
                end,
                getPosition = function()
                    return { x = COLLAPSE_HOME.x, y = 1.01, z = COLLAPSE_HOME.z }
                end,
                takeObject = function()
                    -- In TTS this is a CLR NullReferenceException that BYPASSES
                    -- pcall and silently aborts the rest of the callback. A plain
                    -- Lua error is as close as a spec can get, and it is
                    -- deliberately loud: nothing may ever call this.
                    error("takeObject on a zero-row dying Deck -- a CLR NRE in TTS")
                end,
            })
            state.deck = _tts_mock.make_object({
                guid = "s41_deck",
                type = "Deck",
                _contained_objects = contained,
                getQuantity = function()
                    return #contained
                end,
                getPosition = function()
                    return { x = COLLAPSE_HOME.x, y = COLLAPSE_HOME.y, z = COLLAPSE_HOME.z }
                end,
                getLock = function()
                    return false
                end,
                setLock = function() end,
                shuffle = function()
                    -- A REAL reorder: an inert shuffle would let "nothing was
                    -- shuffled" pass by accident.
                    shuffles = shuffles + 1
                    local first = table.remove(contained, 1)
                    table.insert(contained, first)
                end,
                takeObject = function(params)
                    params = params or {}
                    local idx
                    if params.guid then
                        for i, c in ipairs(contained) do
                            if c.GUID == params.guid then
                                idx = i
                                break
                            end
                        end
                    elseif params.top and #contained > 0 then
                        idx = 1
                    end
                    if not idx then
                        return nil
                    end
                    local row = table.remove(contained, idx)
                    local pos = params.position or { x = COLLAPSE_HOME.x, y = COLLAPSE_HOME.y + 3, z = COLLAPSE_HOME.z }
                    local card = moving_card(row.GUID, row.Nickname, pos)
                    if #contained == 1 then
                        -- THE COLLAPSE. The last row becomes a bare Card at the
                        -- home, keeping its own row GUID, and the box starts dying.
                        local last = table.remove(contained, 1)
                        state.lone = moving_card(last.GUID, last.Nickname, {
                            x = COLLAPSE_HOME.x,
                            y = 0.95,
                            z = COLLAPSE_HOME.z,
                        })
                        state.dying = true
                    end
                    if params.callback_function then
                        params.callback_function(card)
                    end
                    return card
                end,
                putObject = function(card)
                    local guid = card and card.getGUID and card.getGUID() or nil
                    if not guid then
                        return
                    end
                    -- Staged ABOVE the box -> putObject inserts at the TOP
                    -- (bridge.lua's own live-verified note).
                    table.insert(contained, 1, { Nickname = card_rows[guid] or "?", GUID = guid })
                end,
            })
            return state.deck, state
        end

        ---Every card the fixture still calls part of the deck: the box's rows,
        ---plus every Card actually LYING at the deck home.
        ---
        ---🔴 IT WALKS `world`, and that is not tidiness. It used to look only at
        ---the rows plus `collapsing.lone`, so a card a take STAGED at the home
        ---and then never moved was structurally invisible to it -- and this
        ---helper is the only physical evidence the "nothing is left at the home"
        ---assertions have. A card already counted as a row (one a rollback has
        ---merged back in) is not counted twice.
        ---@return string[]
        local function box_names()
            local out = {}
            local counted = {}
            local data = collapsing and collapsing.deck.getData()
            for _, c in ipairs((data and data.ContainedObjects) or {}) do
                table.insert(out, c.Nickname)
                counted[c.GUID] = true
            end
            local guids = {}
            for g in pairs(world) do
                table.insert(guids, g)
            end
            table.sort(guids)
            for _, g in ipairs(guids) do
                local obj = world[g]
                if not counted[g] and obj.type == "Card" then
                    local p = obj.getPosition()
                    if math.abs(p.x - COLLAPSE_HOME.x) < 1.5 and math.abs(p.z - COLLAPSE_HOME.z) < 1.5 then
                        table.insert(out, obj.getName())
                    end
                end
            end
            return out
        end

        ---@param names string[]
        local function install_collapsing_deck(names)
            shuffles = 0
            world = {}
            card_rows = {}
            local d, state = collapsing_deck(names)
            deck = d
            collapsing = state
            State.players.player1.deck = {}
            for _, n in ipairs(names) do
                table.insert(State.players.player1.deck, n)
            end
            Bridge._deck_guids = {}
            Bridge._deck_objects = {}
            Bridge._in_flight_take_guids = {}
            Bridge._resolve_deck = function(pk)
                if pk ~= "player1" then
                    return nil
                end
                if not state.dying then
                    return state.deck
                end
                return state.dying_deck
            end
            -- An object exists on the table only if something put it there;
            -- unknown guids fall through to the mock's default, which is what
            -- lets the hand zone resolve.
            _G.getObjectFromGUID = function(g)
                local obj = world[g]
                if obj then
                    return obj
                end
                return saved_get_guid(g)
            end
            _G.getAllObjects = function()
                -- Enumerated by GUID, not by `pairs`: the lone-Card scan is
                -- nearest-wins and two cards at the deck home tie at 0.00, so a
                -- hash-order walk would decide a tie differently between runs.
                local guids = {}
                for g in pairs(world) do
                    table.insert(guids, g)
                end
                table.sort(guids)
                local out = {}
                for _, g in ipairs(guids) do
                    table.insert(out, world[g])
                end
                table.insert(out, state.dying and state.dying_deck or state.deck)
                return out
            end
            return deck
        end

        ---Count every `Phases._shuffle_deck` call for the duration of one test.
        ---A logical Fisher-Yates permutes in place and changes no membership, so
        ---counting the CALL is the only deterministic detector for it.
        ---@return fun(): integer
        local function spy_logical_shuffle()
            local n = 0
            local real = Phases._shuffle_deck
            Phases._shuffle_deck = function(pk)
                n = n + 1
                return real(pk)
            end
            finally(function()
                Phases._shuffle_deck = real
            end)
            return function()
                return n
            end
        end

        ---@param needle string
        ---@return boolean
        local function said(needle)
            for _, l in ipairs(lines) do
                if string.find(l, needle, 1, true) then
                    return true
                end
            end
            return false
        end

        ---@param list string[]|nil
        ---@param name string
        ---@return boolean
        local function has(list, name)
            for _, c in ipairs(list or {}) do
                if c == name then
                    return true
                end
            end
            return false
        end

        ---Count on_card_discarded fires for the duration of one test.
        ---@param source string|nil only count this `source`, or all when nil
        ---@return fun(): integer
        local function count_discards(source)
            local n = 0
            Events.on("on_card_discarded", function(d)
                if not source or (d and d.source == source) then
                    n = n + 1
                end
            end, { source_id = "s41_discard_spy", priority = 1 })
            return function()
                return n
            end
        end

        ---A spell fixture with BOTH halves -- Spells.get_echo_cost returns early
        ---for a card with no DEFINITIONS entry, which prices this legacy's FREE
        ---cast at full echo and then reports it unaffordable.
        ---@param name string
        ---@param spell_type string
        ---@param target_filter string|nil
        local function define_spell(name, spell_type, target_filter)
            CARD_DB[name] = { card_type = spell_type, echo_cost = 2 }
            Spells.DEFINITIONS[name] = {
                spell_type = spell_type,
                echo_cost = 2,
                effect = "heal",
                amount = 5,
                target_filter = target_filter,
            }
        end

        before_each(function()
            -- Loaded HERE, not at file scope -- see the block comment. `require`
            -- caches, so the module is only executed on the first test that gets
            -- here; `register_event_handlers` is idempotent and has to re-run
            -- anyway, because the outer before_each has just called Events.reset().
            bridge_was_absent = _G.Bridge == nil
            saved_bridge = _G.Bridge
            require("bridge")
            Bridge.register_event_handlers()

            saved_resolve = Bridge._resolve_deck
            saved_get_guid = _G.getObjectFromGUID
            saved_get_all = _G.getAllObjects
            saved_print = _G.printToAll

            world = {}
            card_rows = {}
            collapsing = nil
            deck = nil
            shuffles = 0
            lines = {}
            _G.printToAll = function(msg)
                table.insert(lines, tostring(msg))
            end
            Bridge._pending_spell_drop = nil
            -- Units here are logical-only (no TTS standees), so the button
            -- painters have nothing to paint. What is under test is which CARD
            -- moved, not the button layer.
            Bridge.show_spell_target_buttons = function() end
            Bridge.clear_unit_buttons = function() end
        end)

        after_each(function()
            if _G.Bridge then
                _G.Bridge._resolve_deck = saved_resolve
            end
            _G.getObjectFromGUID = saved_get_guid
            _G.getAllObjects = saved_get_all
            _G.printToAll = saved_print
            _G.Bridge = saved_bridge
            if bridge_was_absent then
                -- This file's outermost after_each (_tts_mock.restore) nils
                -- `_G.Bridge` again for every test whose snapshot recorded it
                -- absent -- and `require` caches. Without dropping the cache
                -- entry, a LATER spec file's own require("bridge") would be a
                -- no-op against a nil global and that whole file would error.
                package.loaded["bridge"] = nil
            end
            State._decision_auto_resolver = nil
            State._on_pending_decision = nil
        end)

        -- -----------------------------------------------------
        -- Ark's Vision -- fire-and-forget, no completion channel
        -- -----------------------------------------------------

        it("Ark's Vision: the peeked spell's REAL card leaves the deck box, with no shuffle", function()
            CARD_DB["AV Spell"] = { card_type = "channel", echo_cost = 2 }
            Legacies.register("player1", "Ark's Vision")
            install_collapsing_deck({ "AV Spell", "Other", "Third" })
            local logical = spy_logical_shuffle()

            Events.fire("on_cards_peeked", {
                player_key = "player1",
                cards = { "AV Spell" },
                source = "deaths_whisper",
            })
            -- S135: the reveal is a choice ("you may reveal one of them"); reveal card 1.
            State.resolve_decision({ card_name = "1" })

            assert.are.same({ "AV Spell" }, State.players.player1.hand, "PRECONDITION: the logical draw happened")
            assert.are.same({ "Other", "Third" }, State.players.player1.deck)
            assert.are.same({ "Other", "Third" }, box_names(), "the REAL card left the deck box")
            assert.are.equal(0, shuffles, "and nothing shuffled the physical deck")
            assert.are.equal(0, logical(), "nor the logical one -- the emitter re-reads deck[1] next")
        end)

        it("Ark's Vision: a take the box refuses puts the card back on TOP and says so", function()
            CARD_DB["AV Spell"] = { card_type = "channel", echo_cost = 2 }
            Legacies.register("player1", "Ark's Vision")
            -- The box does not hold the card the engine believes is on top, so
            -- the take fails for a REAL reason ("not found in deck") rather than
            -- the headless one -- which is what makes the wrapper repair.
            install_collapsing_deck({ "Other", "Third" })
            State.players.player1.deck = { "AV Spell", "Other", "Third" }
            State.players.player1.hand = {}

            Events.fire("on_cards_peeked", {
                player_key = "player1",
                cards = { "AV Spell" },
                source = "deaths_whisper",
            })
            -- S135: the reveal is a choice ("you may reveal one of them"); reveal card 1.
            State.resolve_decision({ card_name = "1" })

            assert.is_false(
                has(State.players.player1.hand, "AV Spell"),
                "the hand must not keep a card the box would not give up"
            )
            assert.are.equal("AV Spell", State.players.player1.deck[1], "it goes back on TOP, where the re-peek looks")
            assert.is_true(said("could not pull"), "and the divergence is announced, not swallowed")
        end)

        -- -----------------------------------------------------
        -- Molech's Augury -- both exits
        -- -----------------------------------------------------

        it("Molech's Augury: the drawn spell's REAL card leaves the box for the hand zone", function()
            CARD_DB["MA Spell"] = { card_type = "channel", echo_cost = 1 }
            Legacies.register("player1", "Molech's Augury")
            install_collapsing_deck({ "MA Spell", "Other", "Third" })
            State._decision_auto_resolver = function()
                return nil
            end

            Events.fire("on_spell_played_from_discard", { player_key = "player1", card_name = "SomeSpell" })

            assert.are.same({ "MA Spell" }, State.players.player1.hand, "PRECONDITION: the logical draw happened")
            assert.are.same({ "Other", "Third" }, box_names(), "the REAL card left the box")
            local card = world["cdk001"]
            assert.is_not_nil(card, "the take really spawned a card object")
            assert.is_not_nil(last_call(card, "setPositionSmooth"), "and something flew it somewhere")
            local p = card.getPosition()
            assert.is_true(
                math.abs(p.x - COLLAPSE_HOME.x) > 1.5 or math.abs(p.z - COLLAPSE_HOME.z) > 1.5,
                "and it is no longer sitting at the deck home"
            )
        end)

        it("Molech's Augury: a discarded reveal lands on the DISCARD pile, face-up", function()
            CARD_DB["MA Unit"] = { card_type = "unit", echo_cost = 3 }
            Legacies.register("player1", "Molech's Augury")
            install_collapsing_deck({ "MA Unit", "Other", "Third" })
            State._decision_auto_resolver = function(d)
                if d.type == "molechs_augury" then
                    return { place = "discard" }
                end
                return nil
            end

            Events.fire("on_spell_played_from_discard", { player_key = "player1", card_name = "SomeSpell" })

            assert.is_true(has(State.players.player1.discard, "MA Unit"), "PRECONDITION: the logical discard happened")
            assert.are.same({ "Other", "Third" }, box_names(), "the REAL card left the box")
            local target = last_call(world["cdk001"], "setPositionSmooth")
            assert.is_not_nil(target, "the card was flown to a pile")
            assert.are.equal(DISCARD_HOME.x, target.x, "at the seat's DISCARD pile x")
            assert.are.equal(DISCARD_HOME.z, target.z, "and its z")
            assert.are.same(
                { x = 0, y = 180, z = 0 },
                last_call(world["cdk001"], "setRotation"),
                "with the discard pile's YAW -- z = 0, so it lies face-UP"
            )
        end)

        it("Molech's Augury: a REPAIRED discard fires no on_card_discarded, so Cursed Resolve gains nothing", function()
            CARD_DB["MA Unit"] = { card_type = "unit", echo_cost = 3 }
            Legacies.register("player1", "Molech's Augury")
            Legacies.register("player1", "Cursed Resolve")
            install_collapsing_deck({ "Other", "Third" })
            State.players.player1.deck = { "MA Unit", "Other", "Third" }
            State.players.player1.echo = 0
            local discards = count_discards()
            State._decision_auto_resolver = function(d)
                if d.type == "molechs_augury" then
                    return { place = "discard" }
                end
                return nil
            end

            Events.fire("on_spell_played_from_discard", { player_key = "player1", card_name = "SomeSpell" })

            assert.are.equal(0, discards(), "the card never left the box, so nothing was discarded")
            assert.are.equal(0, State.players.player1.echo, "and Cursed Resolve's +2 must not fire for a repaired card")
            assert.are.equal("MA Unit", State.players.player1.deck[1], "the repair put it back on TOP")
            assert.are.equal(0, #State.players.player1.discard, "and pulled it back out of the discard list")
        end)

        -- -----------------------------------------------------
        -- Chaotic Impulse -- the discard exit and all four play-branch exits
        -- -----------------------------------------------------

        ---Fire the real defeat payload shape (combat.lua:1070-1078).
        local function fire_defeat()
            CARD_DB["CI Dead"] = CARD_DB["CI Dead"] or { card_type = "unit", echo_cost = 2 }
            Events.fire("on_unit_defeated", {
                unit_id = "s41_dead",
                owner = "player1",
                card_name = "CI Dead",
            })
        end

        ---Put a live activation under the free cast, the way the existing
        ---Chaotic Impulse tests do.
        local function activate_caster()
            make_unit("s41_caster", "player1", "TestUnit")
            setup_activation("s41_caster")
            State.players.player1.echo = 10
        end

        it("Chaotic Impulse: the discarded reveal's REAL card lands on the discard pile, once", function()
            CARD_DB["CI Unit"] = { card_type = "unit", echo_cost = 2 }
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Unit", "Other", "Third" })
            local discards = count_discards("chaotic_impulse")
            State._decision_auto_resolver = function()
                return nil
            end

            fire_defeat()

            assert.are.equal(1, discards(), "on_card_discarded fired exactly once")
            assert.is_true(has(State.players.player1.discard, "CI Unit"))
            assert.are.same({ "Other", "Third" }, box_names(), "the REAL card left the box")
            local target = last_call(world["cdk001"], "setPositionSmooth")
            assert.is_not_nil(target)
            assert.are.equal(DISCARD_HOME.x, target.x, "and landed on the discard pile")
            assert.are.equal(DISCARD_HOME.z, target.z)
        end)

        it("Chaotic Impulse: the free cast arms the drop capture with the TAKE's guid", function()
            define_spell("CI Spell", "channel", nil)
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Spell", "Other", "Third" })
            activate_caster()

            local captured
            local real_capture = Bridge.capture_spell_drop
            Bridge.capture_spell_drop = function(guid, pk, name)
                captured = { guid = guid, pk = pk, name = name }
                return real_capture(guid, pk, name)
            end
            finally(function()
                Bridge.capture_spell_drop = real_capture
            end)

            fire_defeat()
            assert.are.equal(
                "chaotic_impulse",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the offer is up"
            )
            State.resolve_decision({ play = true })

            assert.is_not_nil(captured, "the capture must be armed before the cast")
            assert.are.equal("cdk001", captured.guid, "with the GUID the take actually produced")
            assert.are.equal("CI Spell", captured.name, "and the card name, so a foreign resolution cannot consume it")
            assert.is_nil(Bridge._pending_spell_drop, "the cast's own resolution consumed it")
            local target = last_call(world["cdk001"], "setPositionSmooth")
            assert.is_not_nil(target, "and the REAL card was flown")
            assert.are.equal(DISCARD_HOME.x, target.x, "to the discard pile, by GUID")
            assert.are.equal(DISCARD_HOME.z, target.z)
        end)

        it("Chaotic Impulse: a REJECTED cast puts the real card back in the box, on TOP", function()
            define_spell("CI Spell", "channel", nil)
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Spell", "Other", "Third" })
            activate_caster()

            local real_play = Spells.play_spell
            Spells.play_spell = function(_pk, _name, _targets, cb)
                local res = { valid = false, reason = "refused for the test" }
                if cb then
                    cb(res)
                end
                return res
            end
            finally(function()
                Spells.play_spell = real_play
            end)

            fire_defeat()
            State.resolve_decision({ play = true })

            -- 🔴 WITHOUT THIS LINE THE TEST PASSES ON THE BROKEN CODE. Every
            -- assertion below is about the card coming BACK, and they are all
            -- trivially true of a card that never left. Measured: at RED this
            -- was the only failing assertion in the test.
            assert.is_not_nil(world["cdk001"], "PRECONDITION: the take really pulled the card out of the box")
            assert.is_false(has(State.players.player1.hand, "CI Spell"), "the reveal is not a free draw")
            assert.are.equal("CI Spell", State.players.player1.deck[1], "it goes back on TOP logically")
            assert.are.equal("CI Spell", box_names()[1], "and the REAL card goes back into the box, on top")
            assert.is_nil(Bridge._pending_spell_drop, "the abandoned capture is released, not left armed")
        end)

        -- S126 (owner ruling 2026-11-15): a revealed spell that is not played
        -- STAYS ON TOP of the deck -- a cancelled
        -- pick is a spell not played -- the card goes back on top, the real card
        -- back INTO the box (it used to fly to the discard pile).
        it("Chaotic Impulse: a CANCELLED target pick puts the real card back on top of the box", function()
            define_spell("CI Spell", "channel", "allies")
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Spell", "Other", "Third" })
            activate_caster()
            make_unit("s41_ally", "player1", "TestUnit")
            local discards = count_discards("chaotic_impulse")

            fire_defeat()
            State.resolve_decision({ play = true })
            assert.are.equal(
                "action_select_spell_target",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the target pick opened"
            )
            State.resolve_decision("cancel")

            assert.is_false(has(State.players.player1.hand, "CI Spell"), "on_cancel takes the card back out of hand")
            assert.is_false(has(State.players.player1.discard, "CI Spell"), "not discarded (owner ruling)")
            assert.are.equal("CI Spell", State.players.player1.deck[1], "it stays on top of the deck")
            assert.are.equal(0, discards(), "no discard, so no on_card_discarded")
            assert.are.equal("CI Spell", box_names()[1], "and the REAL card is back on top of the box")
        end)

        it("Chaotic Impulse: a REFUSED target render puts the real card back in the box", function()
            define_spell("CI Spell", "channel", "allies")
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Spell", "Other", "Third" })
            activate_caster()
            make_unit("s41_ally", "player1", "TestUnit")
            local discards = count_discards("chaotic_impulse")

            fire_defeat()
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_target" then
                    error("simulated render fault")
                end
            end
            State.resolve_decision({ play = true })

            -- The same vacuity guard as the REJECTED-cast test above: "it came
            -- back" says nothing unless it went.
            assert.is_not_nil(world["cdk001"], "PRECONDITION: the take really pulled the card out of the box")
            assert.is_false(has(State.players.player1.hand, "CI Spell"), "a refusal must unwind the hand insert")
            assert.are.equal("CI Spell", State.players.player1.deck[1], "and put the card back on TOP")
            assert.is_false(
                has(State.players.player1.discard, "CI Spell"),
                "but NOT discard it -- the player never declined"
            )
            assert.are.equal(0, discards())
            assert.are.equal("CI Spell", box_names()[1], "and the REAL card is back in the box")
        end)

        it("Chaotic Impulse: a take the box refuses plays nothing and releases the chain key", function()
            define_spell("CI Spell", "channel", nil)
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "Other", "Third" })
            State.players.player1.deck = { "CI Spell", "Other", "Third" }
            State.players.player1.hand = {}
            activate_caster()

            fire_defeat()
            State.resolve_decision({ play = true })

            assert.is_false(has(State.players.player1.hand, "CI Spell"), "nothing is held")
            assert.is_false(has(State.players.player1.discard, "CI Spell"), "and nothing is discarded")
            assert.are.equal("CI Spell", State.players.player1.deck[1], "the wrapper repaired it to the TOP")
            assert.is_nil(
                Legacies._chain_sources["chaotic_impulse:player1"],
                "and finish() ran, so the legacy is not disabled for the rest of the game"
            )
        end)

        it("Chaotic Impulse: a take that FAILS AT THE PLACEMENT still discards nothing", function()
            -- 🔴 THE TEST ABOVE CANNOT SEE THE DIFFERENCE, and this one exists
            -- because a mutation proved it. Making the failed-take arm run
            -- `discard_revealed(finish)` instead of `finish()` left the suite
            -- fully green there: the deck box does not hold the card in that
            -- setup, so the follow-up DISCARD take fails too and the wrapper's
            -- repair pulls the card straight back out of the discard list. The
            -- two behaviours converge and the assertion is blind.
            --
            -- The discriminating shape is a take the box CAN serve but whose
            -- DESTINATION refuses: with no hand zone to deal into,
            -- Bridge._place_card_obj_in_hand returns false, the core puts the
            -- card back in the box itself and reports a placement failure. A
            -- follow-up discard take would then SUCCEED -- and must not happen.
            define_spell("CI Spell", "channel", nil)
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Spell", "Other", "Third" })
            activate_caster()
            Bridge._hand_zone_guids.player1 = nil

            fire_defeat()
            State.resolve_decision({ play = true })

            assert.is_not_nil(world["cdk001"], "PRECONDITION: the take really pulled the card out of the box")
            assert.is_false(has(State.players.player1.hand, "CI Spell"), "nothing is held")
            assert.is_false(
                has(State.players.player1.discard, "CI Spell"),
                "and nothing is discarded -- the player never declined, so the card's own fallback is not reached"
            )
            assert.are.equal("CI Spell", State.players.player1.deck[1], "it is back on TOP")
            assert.are.equal("CI Spell", box_names()[1], "and the core put the REAL card back in the box")
            local target = last_call(world["cdk001"], "setPositionSmooth")
            assert.is_true(
                target == nil or target.x ~= 20,
                "and NOTHING flew it to the discard pile -- a card on the pile that the deck also lists is the "
                    .. "divergence this whole change exists to prevent"
            )
        end)

        it("Chaotic Impulse: an OUTER drag's capture survives the free cast (S41 L2-1)", function()
            -- 🔴 `Bridge._pending_spell_drop` IS ONE SLOT, AND THIS OVERWROTE IT.
            -- Echo of Sarstan nests exactly this way: the seat DRAGS a spell,
            -- `main._handle_action_card_drop` arms the capture with that physical
            -- card, the cast resolves something that defeats a unit, and Chaotic
            -- Impulse's free cast arms the slot again. Our own resolution then
            -- consumes the slot, so when the OUTER cast settles there is nothing
            -- armed: its physical card is never filed to the discard and sits on
            -- the battlefield while the engine has already spent it -- the S30 F5
            -- desync, from the one direction F5 does not cover.
            define_spell("CI Spell", "channel", nil)
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Spell", "Other", "Third" })
            activate_caster()

            -- The OUTER drag, armed before our trigger fires.
            Bridge.capture_spell_drop("outer41", "player1", "Outer Spell")

            fire_defeat()
            assert.are.equal(
                "chaotic_impulse",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the offer is up"
            )
            State.resolve_decision({ play = true })

            local pending = Bridge._pending_spell_drop
            assert.is_not_nil(pending, "the outer drag still owns the slot once our free cast is done")
            assert.are.equal("outer41", pending and pending.guid)
            assert.are.equal("Outer Spell", pending and pending.card_name)

            -- ...and is still consumed by the OUTER cast's own resolution.
            Events.fire("on_spell_resolved", { player_key = "player1", card_name = "Outer Spell" })
            assert.is_nil(Bridge._pending_spell_drop, "which is the only thing that files that card away")
        end)

        it("Chaotic Impulse: a junk value in the drop slot still completes the chain (S41 N1)", function()
            -- 🔴 THE RESTORE SITS IMMEDIATELY BEFORE THE ONLY `finish()`, so
            -- anything it throws freezes the defeat drain and leaves
            -- `_chain_sources` set -- disabling this legacy for the rest of the
            -- game. `Bridge._pending_spell_drop` is a plain global slot; reading
            -- `.guid` off it without a type test is the same unguarded-index
            -- class the rest of this handler is written against.
            --
            -- The cast is resumed OUT OF BAND on purpose: `Spells.play_spell`'s
            -- callback really does arrive later (a target prompt, a Persist
            -- window, a counter), and only then is the throw outside the mirror's
            -- own pcall -- which is the arm that has no `finish()` behind it.
            define_spell("CI Spell", "channel", nil)
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Spell", "Other", "Third" })
            activate_caster()

            local resume
            local real_play = Spells.play_spell
            Spells.play_spell = function(_pk, _name, _targets, cb)
                resume = cb
                return { valid = true }
            end
            finally(function()
                Spells.play_spell = real_play
            end)

            fire_defeat()
            State.resolve_decision({ play = true })
            assert.is_function(resume, "PRECONDITION: the free cast is in flight")
            assert.is_not_nil(
                Legacies._chain_sources["chaotic_impulse:player1"],
                "PRECONDITION: the chain is still open"
            )

            -- Something else leaves a non-table in the slot while our cast runs.
            Bridge._pending_spell_drop = true

            assert.has_no.errors(function()
                resume({ valid = true })
            end)
            assert.is_nil(
                Legacies._chain_sources["chaotic_impulse:player1"],
                "finish() ran, so the drain completes and the legacy is not disabled for the game"
            )
        end)

        it("Ark's Vision: a mirror that THROWS puts the card back on TOP, not in the hand (S41 L4-2)", function()
            -- 🔴 THE WRAPPER'S PROMISE AND ITS THROW ARM DISAGREED. All four
            -- legacy callers are written on "ok == false means nothing moved and
            -- the engine has been put back" -- which the mirror's own repair
            -- makes true for a refusal. A THROW never reaches that repair, so the
            -- wrapper fabricated `ok = false` with the card still in hand and
            -- gone from the deck: a free draw out of a failure.
            CARD_DB["AV Spell"] = { card_type = "channel", echo_cost = 2 }
            Legacies.register("player1", "Ark's Vision")
            install_collapsing_deck({ "AV Spell", "Other", "Third" })
            local real_mirror = Phases.mirror_deck_takes_no_shuffle
            finally(function()
                Phases.mirror_deck_takes_no_shuffle = real_mirror
            end)
            Phases.mirror_deck_takes_no_shuffle = function()
                error("a stale wrapper deep inside the mirror")
            end

            Events.fire("on_cards_peeked", {
                player_key = "player1",
                cards = { "AV Spell" },
                source = "deaths_whisper",
            })
            -- S135: the reveal is a choice; reveal card 1 (else this passes vacuously).
            State.resolve_decision({ card_name = "1" })

            assert.is_false(
                has(State.players.player1.hand, "AV Spell"),
                "a take whose fate is unknown may not leave the card in hand"
            )
            assert.are.equal("AV Spell", State.players.player1.deck[1], "it goes back on TOP, where the re-peek looks")
        end)

        it("Chaotic Impulse: a CANCELLED pick whose reveal is gone still puts the real card back (S41 L4-4)", function()
            -- `on_cancel` returns the card to the top and then discards it. When
            -- the reveal is NOT on top any more -- something spent it out of hand
            -- while the picker was up -- the logical half correctly does nothing
            -- and says so. The PHYSICAL card the take had already pulled out of
            -- the box was then left orphaned: no discard, no reinsert, `take_guid`
            -- dropped with the closure, and a card lying loose that the engine
            -- still lists in the deck.
            define_spell("CI Spell", "channel", "allies")
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "CI Spell", "Other", "Third" })
            activate_caster()
            make_unit("s41_ally2", "player1", "TestUnit")

            fire_defeat()
            State.resolve_decision({ play = true })
            assert.are.equal(
                "action_select_spell_target",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the target pick opened"
            )
            assert.is_not_nil(world["cdk001"], "PRECONDITION: the take really pulled the card out of the box")
            -- Something else spends the reveal out of hand while the pick is up.
            for i = #State.players.player1.hand, 1, -1 do
                if State.players.player1.hand[i] == "CI Spell" then
                    table.remove(State.players.player1.hand, i)
                end
            end

            State.resolve_decision("cancel")

            assert.are.equal("CI Spell", box_names()[1], "the real card goes back in the box instead of vanishing")
            assert.is_false(has(State.players.player1.discard, "CI Spell"), "nothing was discarded logically")
            assert.is_true(said("back into the deck box"), "and the orphan is announced, not dropped silently")
        end)

        it(
            "Chaotic Impulse: a REJECTED cast puts the card back even when its GUID will not resolve (S41 L6-2)",
            function()
                -- 🔴 THE LOOKUP THE TAKE CORE EXISTS TO AVOID. A card a take has just
                -- spawned is not guaranteed resolvable by `getObjectFromGUID` in the
                -- frame it was taken -- which is why the core hands the OBJECT to
                -- `place` rather than re-resolving it. The rollback here reduced the
                -- take back to a guid and re-resolved it, so on exactly the frame the
                -- core defends against, the card was beaconed about and abandoned.
                define_spell("CI Spell", "channel", nil)
                Legacies.register("player1", "Chaotic Impulse")
                install_collapsing_deck({ "CI Spell", "Other", "Third" })
                activate_caster()
                local strict = _G.getObjectFromGUID
                _G.getObjectFromGUID = function(g)
                    if g == "cdk001" then
                        return nil
                    end
                    return strict(g)
                end

                local real_play = Spells.play_spell
                Spells.play_spell = function(_pk, _name, _targets, cb)
                    local res = { valid = false, reason = "refused for the test" }
                    if cb then
                        cb(res)
                    end
                    return res
                end
                finally(function()
                    Spells.play_spell = real_play
                end)

                fire_defeat()
                State.resolve_decision({ play = true })

                assert.is_not_nil(world["cdk001"], "PRECONDITION: the take really pulled the card out of the box")
                assert.are.equal("CI Spell", box_names()[1], "and the OBJECT put it back, with no guid to resolve")
            end
        )

        it("Ark's Vision and Chaotic Impulse on a TWO-card deck: both real cards leave, across the collapse", function()
            CARD_DB["AV Spell"] = { card_type = "channel", echo_cost = 2 }
            CARD_DB["CI Unit"] = { card_type = "unit", echo_cost = 2 }
            Legacies.register("player1", "Ark's Vision")
            Legacies.register("player1", "Chaotic Impulse")
            install_collapsing_deck({ "AV Spell", "CI Unit" })
            -- S135: the reveal is a choice; reveal card 1, nothing else answers.
            State._decision_auto_resolver = function(d)
                if d.type == "arks_vision" then
                    return { card_name = "1" }
                end
                return nil
            end

            fire_defeat()

            assert.are.same({ "AV Spell" }, State.players.player1.hand, "Ark's Vision drew the peeked spell")
            assert.is_true(has(State.players.player1.discard, "CI Unit"), "and Chaotic Impulse discarded the re-peek")
            assert.are.equal(0, #State.players.player1.deck, "the engine's deck is empty")
            assert.are.same({}, box_names(), "and so is the box -- BOTH real cards left the home")
            local lone_target = last_call(collapsing.lone, "setPositionSmooth")
            assert.is_not_nil(lone_target, "the second take crossed the collapse and moved the LONE card")
            assert.are.equal(DISCARD_HOME.x, lone_target.x, "onto the discard pile")
            assert.are.equal(DISCARD_HOME.z, lone_target.z)
        end)
    end)
end)
