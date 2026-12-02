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

-- File scope on purpose: busted executes a describe's body when it RUNS that
-- block, so under --shuffle the sibling describe("State.set_hot_seat") below can
-- run first and would find a nil `State`. See the same note in spec/main_spec.lua.
require("config")
require("state")
-- events, at FILE scope like the rest (G8): State.note_decision_gave_up fires
-- on_decision_gave_up through Events, and the give-up specs below register a
-- handler to prove it. state.lua feature-detects `Events` at call time, so a
-- spec file that never loaded it would exercise the nil branch and silently
-- assert nothing.
require("events")
require("test_harness")

describe("State", function()
    before_each(function()
        State.init()
    end)

    -- File-wide teardown for the decision-system UI hook. State.init()
    -- (the before_each above) does not touch State._on_pending_decision --
    -- several decision-system specs throughout this file set it directly to
    -- force a throw/render path, and some of those installed hooks have
    -- real side effects (not just throwing) tied to a specific decision
    -- type (e.g. "a", reused as a generic placeholder type across dozens of
    -- specs in this file). Left unreset, a leaked hook silently corrupts an
    -- unrelated LATER test under busted --shuffle (proven, twice, while
    -- verifying the second re-audit's own specs). Harmless for every test
    -- that never sets this field.
    after_each(function()
        State._on_pending_decision = nil
    end)

    describe("init", function()
        it("sets current_phase to setup", function()
            assert.are.equal("setup", State.current_phase)
        end)

        it("sets round to 1", function()
            assert.are.equal(1, State.round)
        end)

        it("sets active_player to player1", function()
            assert.are.equal("player1", State.active_player)
        end)

        it("sets initiative to player1", function()
            assert.are.equal("player1", State.initiative)
        end)

        it("creates player1 with echo=0, mastery=0, color=Red", function()
            local p = State.players.player1
            assert.is_not_nil(p)
            assert.are.equal(0, p.echo)
            assert.are.equal(0, p.mastery)
            assert.are.equal("Red", p.color)
        end)

        it("creates player2 with echo=0, mastery=0, color=Blue", function()
            local p = State.players.player2
            assert.is_not_nil(p)
            assert.are.equal(0, p.echo)
            assert.are.equal(0, p.mastery)
            assert.are.equal("Blue", p.color)
        end)

        it("creates empty card zones for each player", function()
            for _, key in ipairs({ "player1", "player2" }) do
                local p = State.players[key]
                assert.are.same({}, p.hand)
                assert.are.same({}, p.deck)
                assert.are.same({}, p.discard)
                assert.are.same({}, p.banish)
                assert.are.same({}, p.seeker_zone)
            end
        end)

        it("creates empty units table", function()
            assert.are.same({}, State.units)
        end)

        it("creates empty relic_display table", function()
            assert.are.same({}, State.relic_display)
        end)

        it("initializes placement, terrain_trays, husk_tray", function()
            assert.are.equal("terrain_size_large", State.placement.stage)
            assert.are.equal(1, State.placement.turn)
            assert.is_nil(State.placement.pending_drop)
            assert.is_table(State.terrain_trays)
            assert.is_table(State.husk_tray)
        end)

        it("initializes relic_display_guids and relic_display_slots as empty tables", function()
            assert.is_table(State.relic_display_guids)
            assert.is_table(State.relic_display_slots)
            assert.are.same({}, State.relic_display_guids)
            assert.are.same({}, State.relic_display_slots)
        end)
    end)

    describe("serialize / deserialize", function()
        it("round-trips default state", function()
            local data = State.serialize()
            State.current_phase = "action"
            State.round = 99
            State.deserialize(data)
            assert.are.equal("setup", State.current_phase)
            assert.are.equal(1, State.round)
        end)

        it("round-trips modified state", function()
            State.round = 5
            State.current_phase = "action"
            State.players.player1.echo = 12
            State.players.player2.mastery = 35
            State.initiative = "player2"

            local data = State.serialize()
            State.init() -- reset
            State.deserialize(data)

            assert.are.equal(5, State.round)
            assert.are.equal("action", State.current_phase)
            assert.are.equal(12, State.players.player1.echo)
            assert.are.equal(35, State.players.player2.mastery)
            assert.are.equal("player2", State.initiative)
        end)

        it("serialized output is a plain table (no functions)", function()
            local data = State.serialize()
            local function check_no_functions(t, path)
                for k, v in pairs(t) do
                    local p = path .. "." .. tostring(k)
                    assert.are_not.equal("function", type(v), "function found at " .. p)
                    if type(v) == "table" then
                        check_no_functions(v, p)
                    end
                end
            end
            check_no_functions(data, "root")
        end)

        it("preserves units table with unit data", function()
            State.add_test_unit({ unit_id = "u1", card_name = "Tarok Beast", owner = "player1" })
            local data = State.serialize()
            State.init()
            State.deserialize(data)
            assert.is_not_nil(State.units.u1)
            assert.are.equal("Tarok Beast", State.units.u1.card_name)
        end)

        it("handles nil data gracefully", function()
            State.round = 5
            State.deserialize(nil)
            assert.are.equal(5, State.round) -- unchanged
        end)

        -- D5: the initiative holder's "who activates first" answer lives on
        -- State.activation_order, which serialize() deep-copies wholesale --
        -- so the field rides along for free. Pinned rather than assumed:
        -- a reload mid-action-phase that lost it would silently hand the first
        -- activation back to the initiative holder.
        it("round-trips activation_order.first_activator", function()
            State.activation_order.first_activator = "player2"
            local data = State.serialize()
            State.init()
            assert.is_nil(State.activation_order.first_activator, "State.init() must not inherit a stale choice")
            State.deserialize(data)
            assert.are.equal("player2", State.activation_order.first_activator)
        end)

        -- S51 CA-36 F1: "somebody HOLDS initiative" is its own serialized fact.
        -- State.initiative is seeded "player1" by State.init, so the field alone
        -- cannot tell a pre-bid seed from a holder; the HUD [INIT] marker and the
        -- Initiative token's onLoad re-sync both read this flag.
        it("State.init leaves initiative_assigned false (the player1 seed is not a holder)", function()
            State.initiative_assigned = true
            State.init()
            assert.is_false(State.initiative_assigned)
        end)

        it("round-trips initiative_assigned", function()
            State.initiative = "player2"
            State.initiative_assigned = true
            local data = State.serialize()
            assert.is_true(data.initiative_assigned)
            State.init()
            State.deserialize(data)
            assert.is_true(State.initiative_assigned)
            assert.are.equal("player2", State.initiative)

            State.init()
            local pre_bid = State.serialize()
            State.initiative_assigned = true
            State.deserialize(pre_bid)
            assert.is_false(State.initiative_assigned, "a pre-bid save restored a holder")
        end)

        it("infers initiative_assigned for a save that predates the flag: false in setup, true past it", function()
            State.deserialize({ current_phase = "setup", initiative = "player1" })
            assert.is_false(State.initiative_assigned, "a pre-flag setup save invented a holder")
            State.init()
            State.deserialize({ current_phase = "action", initiative = "player2" })
            assert.is_true(State.initiative_assigned, "a pre-flag mid-game save lost its holder")
        end)

        it("round-trips relic_display_guids and relic_display_slots", function()
            State.relic_display_guids = { ["Boots of Celerity"] = "abc123" }
            State.relic_display_slots = { { 1.5, 1.05, -2.0 } }
            local data = State.serialize()
            State.init()
            assert.are.same({}, State.relic_display_guids)
            State.deserialize(data)
            assert.are.equal("abc123", State.relic_display_guids["Boots of Celerity"])
            assert.are.equal(1.5, State.relic_display_slots[1][1])
        end)

        it("round-trips husk.guid", function()
            State.husks["h1"] = { guid = "tts_husk_guid_xyz", position = { 0, 1, 0 }, active = true }
            local data = State.serialize()
            State.init()
            assert.is_nil(State.husks["h1"])
            State.deserialize(data)
            assert.are.equal("tts_husk_guid_xyz", State.husks["h1"].guid)
        end)

        it("round-trips unit.relic_card_guid", function()
            State.add_test_unit({ unit_id = "u1" })
            State.units.u1.relic_card_guid = "relic_card_guid_abc"
            local data = State.serialize()
            State.init()
            State.deserialize(data)
            assert.are.equal("relic_card_guid_abc", State.units.u1.relic_card_guid)
        end)

        -- A8. `unit.skills` is the ONLY table in the save that can carry grant
        -- provenance: EffectRegistry._effects is module-level and dies with the
        -- VM, so `source_type = "legacy"` never survived a reload and a granted
        -- skill came back indistinguishable from a printed one — with no
        -- un-grant path. EffectRegistry.grant_skill now stamps
        -- `granted_by`/`granted_type` on the entry, which makes those two
        -- fields load-bearing state rather than decoration. Pinned here so a
        -- future serializer that whitelists unit fields (rather than
        -- deep_copying them) cannot drop them silently.
        it("round-trips the granted_by / granted_type provenance marker on unit.skills", function()
            State.add_test_unit({ unit_id = "u1" })
            State.units.u1.skills = {
                {
                    name = "Persist",
                    level = 1,
                    granted_by = "u1:legacy:Undying Will:Persist",
                    granted_type = "legacy",
                },
                { name = "Defense", level = 2 },
            }
            local data = State.serialize()
            State.init()
            State.deserialize(data)
            local skills = State.units.u1.skills
            assert.are.equal(2, #skills)
            assert.are.equal("u1:legacy:Undying Will:Persist", skills[1].granted_by)
            assert.are.equal("legacy", skills[1].granted_type)
            -- A native entry must stay unmarked — that is what makes it
            -- un-removable by EffectRegistry.ungrant_skill.
            assert.is_nil(skills[2].granted_by)
        end)
    end)

    describe("snapshot / restore_snapshot", function()
        it("creates a deep copy", function()
            local snap = State.snapshot()
            assert.are.equal("setup", snap.current_phase)
            assert.are.equal(1, snap.round)
        end)

        it("modifications after snapshot do not affect snapshot", function()
            local snap = State.snapshot()
            State.round = 99
            State.players.player1.echo = 50
            assert.are.equal(1, snap.round)
            assert.are.equal(0, snap.players.player1.echo)
        end)

        it("restore_snapshot overwrites current state", function()
            State.round = 5
            State.current_phase = "action"
            local snap = State.snapshot()

            State.init() -- reset
            assert.are.equal(1, State.round)

            State.restore_snapshot(snap)
            assert.are.equal(5, State.round)
            assert.are.equal("action", State.current_phase)
        end)

        it("restores units table", function()
            State.add_test_unit({ unit_id = "u1" })
            local snap = State.snapshot()
            State.init()
            assert.is_nil(State.units.u1)
            State.restore_snapshot(snap)
            assert.is_not_nil(State.units.u1)
        end)
    end)

    describe("reset_to_test_state", function()
        it("creates a minimal valid state", function()
            State.reset_to_test_state()
            assert.are.equal("action", State.current_phase)
            assert.are.equal(1, State.round)
        end)

        it("creates both players", function()
            State.reset_to_test_state()
            assert.is_not_nil(State.players.player1)
            assert.is_not_nil(State.players.player2)
        end)
    end)

    describe("add_test_unit", function()
        it("adds a unit to State.units", function()
            local uid = State.add_test_unit({})
            assert.is_not_nil(State.units[uid])
        end)

        it("uses provided opts fields", function()
            local uid = State.add_test_unit({
                unit_id = "my_unit",
                card_name = "Vorendal",
                owner = "player2",
                max_health = 8,
            })
            assert.are.equal("my_unit", uid)
            local u = State.units.my_unit
            assert.are.equal("Vorendal", u.card_name)
            assert.are.equal("player2", u.owner)
            assert.are.equal(8, u.max_health)
            assert.are.equal(8, u.health)
        end)

        it("generates a unique unit_id if not provided", function()
            local uid1 = State.add_test_unit({})
            local uid2 = State.add_test_unit({})
            assert.are_not.equal(uid1, uid2)
        end)

        it("defaults health to max_health", function()
            State.add_test_unit({ unit_id = "u1", max_health = 6 })
            assert.are.equal(6, State.units.u1.health)
        end)

        it("defaults conditions to empty table", function()
            State.add_test_unit({ unit_id = "u1" })
            assert.are.same({}, State.units.u1.conditions)
        end)

        it("defaults exhausted to false", function()
            State.add_test_unit({ unit_id = "u1" })
            assert.is_false(State.units.u1.exhausted)
        end)

        it("defaults deployed_this_round to false", function()
            State.add_test_unit({ unit_id = "u1" })
            assert.is_false(State.units.u1.deployed_this_round)
        end)

        it("allows setting health different from max_health", function()
            State.add_test_unit({ unit_id = "u1", health = 3, max_health = 6 })
            assert.are.equal(3, State.units.u1.health)
            assert.are.equal(6, State.units.u1.max_health)
        end)
    end)

    describe("decision system", function()
        it("auto-resolver invokes callback synchronously with true", function()
            State._decision_auto_resolver = function()
                return true
            end
            local result
            State.set_pending_decision({
                type = "persist",
                unit_id = "u1",
                callback = function(choice)
                    result = choice
                end,
            })
            assert.is_true(result)
            assert.is_nil(State.pending_decision)
            State._decision_auto_resolver = nil
        end)

        it("auto-resolver invokes callback with false", function()
            State._decision_auto_resolver = function()
                return false
            end
            local result
            State.set_pending_decision({
                type = "persist",
                unit_id = "u1",
                callback = function(choice)
                    result = choice
                end,
            })
            assert.is_false(result)
            State._decision_auto_resolver = nil
        end)

        it("auto-resolver receives decision_data for conditional logic", function()
            State._decision_auto_resolver = function(d)
                return d.type == "persist"
            end
            local result
            State.set_pending_decision({
                type = "persist",
                unit_id = "u1",
                callback = function(choice)
                    result = choice
                end,
            })
            assert.is_true(result)
            State._decision_auto_resolver = nil
        end)

        it("without auto-resolver stores pending_decision", function()
            State._decision_auto_resolver = nil
            State.set_pending_decision({
                type = "protection",
                unit_id = "u2",
                callback = function() end,
            })
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("protection", State.pending_decision.type)
        end)

        it("resolve_decision consumes pending and invokes callback", function()
            State._decision_auto_resolver = nil
            local result
            State.set_pending_decision({
                type = "test",
                callback = function(choice)
                    result = choice
                end,
            })
            assert.is_not_nil(State.pending_decision)
            State.resolve_decision("yes")
            assert.is_nil(State.pending_decision)
            assert.are.equal("yes", result)
        end)
    end)

    -- =========================================================
    -- Decision queue (Task B1): shared engine-level FIFO backing
    -- State.pending_decision's single slot. See lua/state.lua's
    -- "Decision queue" section for the contract this locks down.
    -- =========================================================
    describe("decision queue", function()
        after_each(function()
            State._decision_auto_resolver = nil
            State._on_pending_decision = nil
        end)

        it("is empty after State.init()", function()
            assert.are.same({}, State._decision_queue)
        end)

        it("serialises two enqueued decisions in order", function()
            local calls = {}
            State.enqueue_decision({
                type = "legacy_a",
                callback = function(choice)
                    table.insert(calls, { "a", choice })
                end,
            })
            State.enqueue_decision({
                type = "legacy_b",
                callback = function(choice)
                    table.insert(calls, { "b", choice })
                end,
            })

            -- First entry is promoted immediately (queue was empty); second
            -- stays queued behind it.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("legacy_a", State.pending_decision.type)
            assert.is_true(State.pending_decision._queued)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("legacy_b", State._decision_queue[1].type)

            State.resolve_decision("first")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("legacy_b", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)

            State.resolve_decision("second")
            assert.is_nil(State.pending_decision)
            assert.are.same({ { "a", "first" }, { "b", "second" } }, calls)
        end)

        it("drops a stale entry whose revalidate returns false instead of showing it", function()
            local shown_types = {}
            State._on_pending_decision = function(d)
                table.insert(shown_types, d.type)
            end

            State.enqueue_decision({
                type = "first",
                callback = function() end,
            })
            State.enqueue_decision({
                type = "stale",
                revalidate = function()
                    return false
                end,
                callback = function()
                    error("stale entry must not resolve")
                end,
            })
            State.enqueue_decision({
                type = "valid",
                revalidate = function()
                    return true
                end,
                callback = function() end,
            })

            State.resolve_decision("done") -- drops "stale", promotes "valid"

            assert.are.same({ "first", "valid" }, shown_types)
            assert.are.equal("valid", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
        end)

        it("a nil revalidate is treated as always valid", function()
            State.enqueue_decision({ type = "first", callback = function() end })
            State.enqueue_decision({ type = "no_revalidate", callback = function() end })

            State.resolve_decision("done")
            assert.are.equal("no_revalidate", State.pending_decision.type)
        end)

        it("revalidate may mutate entry.context before promotion", function()
            State.enqueue_decision({ type = "first", callback = function() end })
            State.enqueue_decision({
                type = "recomputed",
                context = { top_card = nil },
                revalidate = function(entry)
                    entry.context.top_card = "Ace"
                    return true
                end,
                callback = function() end,
            })

            State.resolve_decision("done")
            assert.are.equal("Ace", State.pending_decision.context.top_card)
        end)

        -- =========================================================
        -- Item 4: the rescue rule is OPT-IN (entry.rescue_on_clobber).
        -- Default stays the pre-existing drop -- an unmarked raiser keeps
        -- getting clobbered on purpose (see phases.lua's
        -- _resume_after_move doc block: "losing a reaction that was never
        -- wired up beats stranding the turn on a decision the player
        -- cannot see or click"). Only an effect that explicitly wants
        -- deferral sets the flag.
        -- =========================================================

        it(
            "the rescue rule restores a displaced queued entry after the displacer resolves, when it opted in",
            function()
                State.enqueue_decision({ type = "legacy", rescue_on_clobber = true, callback = function() end })
                assert.are.equal("legacy", State.pending_decision.type)

                -- A Death Throes continuation raises Persist directly (not via
                -- the queue) and displaces the queued legacy prompt.
                local persist_result
                State.set_pending_decision({
                    type = "persist",
                    callback = function(choice)
                        persist_result = choice
                    end,
                })

                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal(1, #State._decision_queue)
                assert.are.equal("legacy", State._decision_queue[1].type)

                State.resolve_decision(true)
                assert.is_true(persist_result)
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("legacy", State.pending_decision.type)
                assert.are.equal(0, #State._decision_queue)
            end
        )

        it(
            "does NOT rescue a displaced queued entry that did not set rescue_on_clobber (opt-in default is drop)",
            function()
                local legacy = { type = "legacy", callback = function() end }
                State.enqueue_decision(legacy)
                assert.are.equal("legacy", State.pending_decision.type)
                assert.is_true(legacy._queued)

                State.set_pending_decision({ type = "persist", callback = function() end })

                -- "legacy" lacked rescue_on_clobber, so it is dropped exactly
                -- like any other pre-existing clobber -- not pushed back onto
                -- the queue.
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal(0, #State._decision_queue)
                -- Its _queued flag must also be cleared on the way out so a
                -- later reuse of this same table cannot be mistaken for a
                -- still-queued entry (Item 5).
                assert.is_nil(legacy._queued)
            end
        )

        -- =========================================================
        -- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 1): a
        -- dropped `_queued` entry's on_refused must still fire. Before this
        -- fix, the DROP branch above (not rescued -- either never opted in,
        -- or opted in and went stale) cleared _queued/_drain_pass_id/
        -- _resolved/_refused and stopped there: on_refused was never even
        -- looked at. Every OTHER refusal path in this file (the hook-throw
        -- branch just below, State._drain_decision_queue's own promote-hook-
        -- failure branch, and main.lua's "no UI branch rendered this"
        -- branch) honors on_refused; this was the one silent exception, and
        -- it is exactly the shape a G2 continuation-style raiser like
        -- Relentless Surge (legacies.lua:142, State.enqueue_decision) can
        -- hit: promoted into pending_decision, then displaced by a second,
        -- unrelated on_activation_start raiser (Soul Tethering,
        -- legacies.lua:1875) that calls State.set_pending_decision bare. See
        -- the matching integration spec in
        -- spec/effects/legacies_spec.lua's "Relentless Surge" describe
        -- block for the real-handler reproduction of this exact collision.
        -- =========================================================
        it(
            "fires on_refused exactly once on a displaced queued entry that gets DROPPED (not rescued) "
                .. "by a plain clobbering set_pending_decision call",
            function()
                local refused_calls = 0
                local legacy = {
                    type = "legacy",
                    on_refused = function()
                        refused_calls = refused_calls + 1
                    end,
                    callback = function() end,
                }
                State.enqueue_decision(legacy)
                assert.are.equal("legacy", State.pending_decision.type)
                assert.is_true(legacy._queued)

                State.set_pending_decision({ type = "persist", callback = function() end })

                assert.are.equal(1, refused_calls, "the dropped entry's on_refused must fire exactly once")
                assert.are.equal("persist", State.pending_decision.type, "the displacer still takes the slot")
                assert.is_nil(legacy._queued, "the dropped entry's bookkeeping flags are still cleared")
            end
        )

        -- =========================================================
        -- Fix round 2 (2026-08-04 Phase C Task 5 review, finding 1): fix
        -- round 1's DROP branch fired displaced.on_refused BEFORE this
        -- function's own State._on_pending_decision hook call rendered
        -- decision_data -- so a REENTRANT set_pending_decision called from
        -- inside on_refused (e.g. Relentless Surge's finish() -> Phases.
        -- _prompt_action() -> another promotion) could silently take the
        -- slot, correctly render itself via its own (nested) hook call, and
        -- then have THIS call's hook fire anyway afterward for the now-stale
        -- decision_data closure -- painting decision_data's UI back over
        -- whatever the reentrant call had just rendered while State.
        -- pending_decision was left pointing at the reentrant decision. The
        -- on-screen prompt and the slotted decision would disagree, and the
        -- reentrant decision's own callback would never actually be
        -- clickable. See legacies_spec.lua's "not stranded when later
        -- displaced" test for the real-handler shape this generalizes.
        -- =========================================================
        it(
            "never re-renders a stale decision_data over a decision that a reentrant on_refused already "
                .. "promoted: the LAST hook call always matches the FINAL State.pending_decision",
            function()
                local hook_calls = {}
                State._on_pending_decision = function(d)
                    table.insert(hook_calls, d.type)
                end

                local legacy = {
                    type = "legacy",
                    on_refused = function()
                        -- Reentrant promotion, simulating Relentless Surge's
                        -- finish() -> Phases._prompt_action() chain-back.
                        State.set_pending_decision({ type = "reentrant", callback = function() end })
                    end,
                    callback = function() end,
                }
                State.enqueue_decision(legacy)
                assert.are.same({ "legacy" }, hook_calls)

                State.set_pending_decision({ type = "displacer", callback = function() end })

                assert.are.equal(
                    "reentrant",
                    State.pending_decision.type,
                    "the reentrant call is the last one to touch the slot"
                )
                assert.are.same(
                    { "legacy", "displacer", "reentrant" },
                    hook_calls,
                    "decision_data (displacer) must be rendered BEFORE on_refused runs, "
                        .. "and must NOT be rendered again afterward"
                )
                assert.are.equal(
                    hook_calls[#hook_calls],
                    State.pending_decision.type,
                    "the LAST thing rendered must always be whatever is actually slotted"
                )
            end
        )

        it(
            "does NOT fire on_refused a second time on a displaced entry that was already _resolved or "
                .. "_refused earlier in its life (one-shot guard, same as every other refusal site)",
            function()
                local refused_calls = 0
                local legacy = {
                    type = "legacy",
                    _queued = true,
                    _refused = true, -- already refused earlier in this life
                    on_refused = function()
                        refused_calls = refused_calls + 1
                    end,
                    callback = function() end,
                }
                State.pending_decision = legacy

                State.set_pending_decision({ type = "persist", callback = function() end })

                assert.are.equal(0, refused_calls, "an already-refused entry's on_refused must not fire again")
            end
        )

        it(
            "does NOT fire on_refused on a displaced queued entry that WAS successfully rescued -- "
                .. "rescue is a deferral, not a refusal",
            function()
                local refused_calls = 0
                State.enqueue_decision({
                    type = "legacy",
                    rescue_on_clobber = true,
                    on_refused = function()
                        refused_calls = refused_calls + 1
                    end,
                    callback = function() end,
                })
                assert.are.equal("legacy", State.pending_decision.type)

                State.set_pending_decision({ type = "persist", callback = function() end })

                assert.are.equal(0, refused_calls, "a rescued entry is paused, not refused")
                assert.are.equal(1, #State._decision_queue)
            end
        )

        it("the rescue rule re-validates a rescued entry and drops it (not re-queues it) if it went stale", function()
            local revalidate_calls = 0
            local refused_calls = 0
            State.enqueue_decision({
                type = "legacy",
                rescue_on_clobber = true,
                revalidate = function()
                    revalidate_calls = revalidate_calls + 1
                    -- Valid at promote time (call 1); stale by the time it
                    -- would be rescued (call 2).
                    return revalidate_calls == 1
                end,
                on_refused = function()
                    refused_calls = refused_calls + 1
                end,
                callback = function() end,
            })
            assert.are.equal("legacy", State.pending_decision.type)
            assert.are.equal(1, revalidate_calls)

            State.set_pending_decision({ type = "persist", callback = function() end })

            assert.are.equal(2, revalidate_calls)
            assert.are.equal("persist", State.pending_decision.type)
            -- Dropped, not rescued, because revalidate returned false the
            -- second time -- this is a DROP, not a successful rescue, so
            -- on_refused fires exactly like the never-opted-in case (fix
            -- round 1, finding 1).
            assert.are.equal(0, #State._decision_queue)
            assert.are.equal(1, refused_calls, "a rescue attempt that goes stale on re-validate is still a drop")
        end)

        it("the rescue rule pushes the displaced entry onto the HEAD of the queue, not the tail", function()
            State.enqueue_decision({ type = "a", rescue_on_clobber = true, callback = function() end }) -- promoted
            State.enqueue_decision({ type = "b", callback = function() end }) -- queued behind "a"

            assert.are.equal("a", State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue)

            State.set_pending_decision({ type = "persist", callback = function() end })

            -- "a" (just displaced) must lead "b" (already queued), i.e. the
            -- displaced entry is pushed onto the HEAD, not appended to the
            -- tail. A tail append would produce {"b", "a"} instead.
            assert.are.equal("persist", State.pending_decision.type)
            assert.are.equal(2, #State._decision_queue)
            assert.are.equal("a", State._decision_queue[1].type)
            assert.are.equal("b", State._decision_queue[2].type)
        end)

        it("does not rescue a plain (non-queued) displaced decision", function()
            State.set_pending_decision({ type = "plain_a", callback = function() end })
            State.set_pending_decision({ type = "plain_b", callback = function() end })

            assert.are.equal("plain_b", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
        end)

        -- =========================================================
        -- Item 3: the rescue rule must terminate within a single drain
        -- pass. Proven by probe: without a same-pass promotion guard, this
        -- exact shape promoted the same entry 51 times inside one
        -- `_drain_decision_queue` call and hung the TTS client (the Lua
        -- frame never returned). The previous spec at this name was
        -- VACUOUS -- its displacer was never resolved, so the drain was
        -- never re-entered and the loop it claimed to guard against could
        -- not have fired either way.
        -- =========================================================
        it(
            "does not loop forever (or double-show) when a rescued entry's drain re-enters synchronously mid-pass",
            function()
                -- A raises decision P from within its own pending-decision
                -- hook; P is a plain (non-queued) decision, so raising it
                -- rescues A (A opted into rescue_on_clobber) onto the queue
                -- HEAD. P then resolves SYNCHRONOUSLY from inside that same
                -- hook call -- mirrors UI_Decision._show_die_roll ->
                -- Combat.await_player_roll firing its callback inline when
                -- Combat._die_override is set, which calls
                -- State.resolve_decision on the spot -- re-entering the
                -- drain before the outer promote step for A has returned.
                local a_shown = 0
                local a_resolved

                -- Wire the hook BEFORE enqueueing -- enqueue_decision drains
                -- synchronously and, with the queue empty, promotes "a"
                -- immediately, which is what fires this hook in the first
                -- place.
                State._on_pending_decision = function(d)
                    if d.type ~= "a" then
                        return
                    end
                    a_shown = a_shown + 1
                    State.set_pending_decision({ type = "p", callback = function() end })
                    State.resolve_decision("p_choice") -- synchronous, re-enters the drain
                end

                State.enqueue_decision({
                    type = "a",
                    rescue_on_clobber = true,
                    callback = function(choice)
                        a_resolved = choice
                    end,
                })

                -- Reaching this assertion at all (rather than hanging) is
                -- the primary regression proof.
                assert.are.equal(1, a_shown)
                assert.is_nil(a_resolved) -- "a" was rescued, not resolved, this pass
                assert.are.equal(0, #State._decision_queue)
                assert.is_nil(State.pending_decision)
                assert.is_false(State._draining_decision_queue)
            end
        )

        it("the auto resolver path never queues", function()
            State._decision_auto_resolver = function()
                return true
            end
            local result
            State.enqueue_decision({
                type = "auto",
                callback = function(choice)
                    result = choice
                end,
            })
            assert.is_true(result)
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
        end)

        it("the auto resolver path still honours revalidate and drops stale entries", function()
            State._decision_auto_resolver = function()
                return true
            end
            local called = false
            State.enqueue_decision({
                type = "auto_stale",
                revalidate = function()
                    return false
                end,
                callback = function()
                    called = true
                end,
            })
            assert.is_false(called)
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
        end)

        it(
            "the auto-resolver branch of set_pending_decision clears _queued (Item 5: a promoted entry that gets "
                .. "auto-resolved on its way through set_pending_decision must not be left spuriously rescuable)",
            function()
                -- The auto-resolver is switched on mid-flight, from inside
                -- revalidate -- simulating a test harness flipping it
                -- between enqueue and promotion. The drain has already set
                -- entry._queued = true (it just popped this entry off the
                -- queue to promote it) by the time set_pending_decision's
                -- auto-resolve branch fires and returns without going
                -- through State.resolve_decision (which is the branch that
                -- normally clears _queued).
                local entry = {
                    type = "late_auto",
                    revalidate = function()
                        State._decision_auto_resolver = function()
                            return true
                        end
                        return true
                    end,
                    callback = function() end,
                }

                State.enqueue_decision(entry)

                assert.is_nil(State.pending_decision)
                assert.is_nil(entry._queued)
            end
        )

        it("does not drain while a decision is already pending", function()
            State.set_pending_decision({ type = "blocking", callback = function() end })
            State.enqueue_decision({ type = "queued", callback = function() end })

            assert.are.equal("blocking", State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue)
        end)

        -- =========================================================
        -- Item 1: State.enqueue_decision and State.resolve_decision must
        -- NEVER throw. Their real callers are BARE (un-pcall'd) event
        -- handlers (Events.fire, lua/events.lua:96-101) and
        -- advance-on-failure continuation drains (combat.lua's three
        -- continuation drains each pcall their own continuation and
        -- advance on failure -- a throw crossing that boundary makes the
        -- NEXT continuation run twice). A failure must still be visible,
        -- just not by throwing: it is recorded on
        -- State._last_decision_drain_error and printed via the existing
        -- printToAll beacon.
        -- =========================================================

        it(
            "a throwing revalidate is reported on State, not thrown, and does not strand the rest of the queue",
            function()
                local shown_types = {}
                State._on_pending_decision = function(d)
                    table.insert(shown_types, d.type)
                end

                State.enqueue_decision({ type = "first", callback = function() end })
                State.enqueue_decision({
                    type = "boom",
                    revalidate = function()
                        error("revalidate blew up")
                    end,
                    callback = function()
                        error("boom must not resolve")
                    end,
                })
                State.enqueue_decision({ type = "survivor", callback = function() end })

                local ok = pcall(State.resolve_decision, "done")

                -- Must NOT throw out of resolve_decision.
                assert.is_true(ok)
                -- ...but the failure must still surface, not be swallowed.
                assert.is_not_nil(State._last_decision_drain_error)
                assert.is_true(tostring(State._last_decision_drain_error):find("revalidate blew up", 1, true) ~= nil)
                -- "boom" throwing must not strand "survivor" behind it: the
                -- drain keeps going past the failed entry.
                assert.are.same({ "first", "survivor" }, shown_types)
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("survivor", State.pending_decision.type)
                assert.are.equal(0, #State._decision_queue)
            end
        )

        it("a throwing pending-decision hook is reported on State, not thrown, out of resolve_decision", function()
            State._on_pending_decision = function(d)
                if d.type == "boom" then
                    error("hook exploded")
                end
            end

            State.enqueue_decision({ type = "first", callback = function() end })
            State.enqueue_decision({ type = "boom", callback = function() end })

            local ok = pcall(State.resolve_decision, "done")

            -- resolve_decision must return normally here -- its only real
            -- callers (Events.fire, combat.lua's continuation drains) are
            -- not pcall'd / advance on failure, and a throw crossing that
            -- boundary strands whatever process is mid-flight (e.g.
            -- process_defeat never reaching _finalize_defeat).
            assert.is_true(ok)
            assert.is_not_nil(State._last_decision_drain_error)
            assert.is_true(tostring(State._last_decision_drain_error):find("hook exploded", 1, true) ~= nil)
            -- 2026-08-03 re-audit (Item 2) supersedes this assertion: "boom"
            -- used to be LEFT as the pending decision here (promoted, but
            -- with a hook that failed to render it) -- exactly the
            -- unrendered-decision-stuck-forever shape re-audit Item 1/Item 2
            -- exist to close. set_pending_decision now pcalls its own hook
            -- call and clears the slot on failure, so "boom" is dropped
            -- (not left stuck unrenderable) and the slot ends up empty.
            assert.is_nil(State.pending_decision)
            assert.are.equal(0, #State._decision_queue)
        end)

        it("re-entrancy via revalidate does not double-promote or reorder", function()
            local shown = {}
            State._on_pending_decision = function(d)
                table.insert(shown, d.type)
            end

            State.enqueue_decision({ type = "a", callback = function() end })
            State.enqueue_decision({
                type = "b",
                revalidate = function()
                    -- Simulate reentrant code that tries to drain again while
                    -- "b" is still mid-validation (queue still holds "c",
                    -- pending is momentarily nil). Without the re-entrancy
                    -- latch this would leapfrog "c" ahead of "b".
                    State._drain_decision_queue()
                    return true
                end,
                callback = function() end,
            })
            State.enqueue_decision({ type = "c", callback = function() end })

            assert.are.same({ "a" }, shown)

            State.resolve_decision("done") -- resolves "a"; drain pops "b"
            assert.are.same({ "a", "b" }, shown)
            assert.are.equal("b", State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("c", State._decision_queue[1].type)

            State.resolve_decision("done2")
            assert.are.same({ "a", "b", "c" }, shown)
            assert.are.equal("c", State.pending_decision.type)
        end)

        -- =========================================================
        -- Item 2: the latch must not get stuck true forever. Two of the
        -- previous exits skipped its clear -- a non-table queue entry
        -- throwing at `entry._queued = nil` (outside the old per-entry
        -- pcall), and the reachable one: promote calls
        -- State.set_pending_decision -> State._on_pending_decision, wired
        -- (main.lua:95) to a hook touching live TTS userdata
        -- (Bridge.switch_seat_for_player / resync_hand_from_physical) that
        -- can throw a CLR NullReferenceException which BYPASSES pcall
        -- entirely (phase_2h.md:693). With no setter and no reset, that
        -- left the queue permanently dead for the rest of the session.
        -- =========================================================

        it("the latch is already released before the pending-decision hook fires", function()
            -- This is the mechanism that makes fix (3) work: a hook that
            -- throws an exception pcall cannot catch (a CLR NRE) can no
            -- longer strand the latch true, because it is already false by
            -- the time the hook runs.
            local latch_during_hook
            State._on_pending_decision = function()
                latch_during_hook = State._draining_decision_queue
            end

            State.enqueue_decision({ type = "x", callback = function() end })

            assert.is_false(latch_during_hook)
        end)

        it(
            "a nested drain triggered from inside the hook is a safe no-op when the hook leaves pending_decision set",
            function()
                -- Realistic case: the real hook (main.lua) only calls Bridge
                -- helpers and UI_Decision.show -- it never touches
                -- State.pending_decision itself. Because set_pending_decision
                -- assigns State.pending_decision BEFORE firing the hook, a
                -- nested _drain_decision_queue() call from inside the hook sees
                -- a non-nil pending_decision and returns immediately. This
                -- guard does not depend on the latch (which is deliberately
                -- released before the hook runs, per fix (3) above) -- it is
                -- what protects against double-promote once the latch is gone.
                local shown = {}
                State._on_pending_decision = function(d)
                    table.insert(shown, d.type)
                    State._drain_decision_queue() -- must be a no-op
                end

                State.enqueue_decision({ type = "a", callback = function() end })
                State.enqueue_decision({ type = "b", callback = function() end })

                assert.are.same({ "a" }, shown)
                assert.are.equal("a", State.pending_decision.type)
                assert.are.equal(1, #State._decision_queue)
                assert.are.equal("b", State._decision_queue[1].type)
            end
        )

        it(
            "a hook that itself clears pending_decision and recurses can trigger the next promotion (documented "
                .. "tradeoff of releasing the latch before the hook; not a stuck latch, not a crash)",
            function()
                -- No real hook does this today. This spec exists to make
                -- the tradeoff from releasing the latch before the
                -- throw-prone hook explicit: the ONLY thing that protected
                -- against this shape under the old (latch-held-throughout)
                -- design was the latch itself, and that is exactly what had
                -- to be relaxed to stop a CLR NRE from stranding it. What
                -- still holds: no crash, no hang, and the latch is not left
                -- stuck true.
                local shown = {}
                State._on_pending_decision = function(d)
                    table.insert(shown, d.type)
                    if d.type == "a" then
                        State.pending_decision = nil
                        State._drain_decision_queue()
                    end
                end

                State.enqueue_decision({ type = "a", callback = function() end })
                State.enqueue_decision({ type = "b", callback = function() end })

                assert.are.same({ "a", "b" }, shown)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
            end
        )

        it("a non-table queue entry does not strand the latch or the rest of the queue", function()
            -- Item 2(a): `entry._queued = nil` must be inside the per-entry
            -- pcall, not before it -- a corrupt/non-table entry throws
            -- right there.
            table.insert(State._decision_queue, "not_a_table")
            State.enqueue_decision({ type = "survivor", callback = function() end })

            assert.is_false(State._draining_decision_queue)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("survivor", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
            assert.is_not_nil(State._last_decision_drain_error)
        end)

        it("State.init() resets a stuck _draining_decision_queue latch", function()
            -- Defense in depth (Item 2 fix 2): even though fix (3) should
            -- prevent the latch from sticking, it must still be resettable
            -- -- a State field with no setter and no reset is a permanent
            -- dead queue with zero recovery.
            State._draining_decision_queue = true

            State.init()

            assert.is_false(State._draining_decision_queue)
            State.enqueue_decision({ type = "x", callback = function() end })
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("x", State.pending_decision.type)
        end)

        it("TestRunner.clear_decision_residue resets a stuck _draining_decision_queue latch", function()
            State._draining_decision_queue = true

            TestRunner.clear_decision_residue()

            assert.is_false(State._draining_decision_queue)
            State.enqueue_decision({ type = "x", callback = function() end })
            assert.is_not_nil(State.pending_decision)
        end)

        it("State.serialize does not include the decision queue", function()
            State.enqueue_decision({ type = "legacy", callback = function() end })
            State.enqueue_decision({ type = "queued", callback = function() end })
            local data = State.serialize()
            assert.is_nil(data._decision_queue)
        end)

        it("TestRunner.clear_decision_residue empties the queue and clears _queued on the outgoing decision", function()
            local blocking = { type = "blocking", callback = function() end }
            State.enqueue_decision(blocking) -- promoted immediately: blocking._queued = true
            State.enqueue_decision({ type = "queued_1", callback = function() end })
            State.enqueue_decision({ type = "queued_2", callback = function() end })
            assert.are.equal(2, #State._decision_queue)
            assert.is_true(blocking._queued)

            TestRunner.clear_decision_residue()

            assert.are.same({}, State._decision_queue)
            assert.is_nil(State.pending_decision)
            -- Item 5: routed through State.clear_pending_decision, so the
            -- outgoing entry's _queued flag is cleared too -- not left
            -- stale true on a decision that is no longer anywhere in the
            -- system.
            assert.is_nil(blocking._queued)
        end)
    end)

    -- =========================================================
    -- 2026-08-03 re-audit: 3 majors + 4 minors found after the first
    -- remediation pass above. Every spec below is numbered against THAT
    -- re-audit's own item list (distinct from -- and, in a couple of cases,
    -- overlapping in file/line with -- the "Item N" labels already used
    -- above for the FIRST audit). Contract being locked down: State.enqueue_
    -- decision, State.set_pending_decision and State.resolve_decision must
    -- NEVER THROW, and must never leave an unrendered decision permanently
    -- occupying State.pending_decision.
    -- =========================================================

    describe("Re-audit Item 1: the drain must not strand the queue behind a failed promotion", function()
        it(
            "clears State.pending_decision when set_pending_decision fails to render an entry, "
                .. "and keeps draining the rest of the queue",
            function()
                local shown = {}
                State._on_pending_decision = function(d)
                    if d.type == "a" then
                        error("hook throws for entry A")
                    end
                    table.insert(shown, d.type)
                end

                State.enqueue_decision({ type = "a", callback = function() end })
                State.enqueue_decision({ type = "b", callback = function() end })

                -- PROVEN pre-fix failure mode: pending stuck on the
                -- unrenderable "a" (the while-loop condition, `pending_decision
                -- == nil`, never sees nil again), "b" stranded behind it
                -- forever.
                assert.are.same({ "b" }, shown)
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("b", State.pending_decision.type)
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
            end
        )
    end)

    describe(
        "Re-audit Item 2: set_pending_decision's OWN hook call must not let a throw escape "
            .. "(61 direct raise sites are continuations inside combat.lua's advance-on-failure drains)",
        function()
            it(
                "a plain Lua error from the pending-decision hook does not propagate out of set_pending_decision",
                function()
                    State._on_pending_decision = function(d)
                        if d.type == "c2_prompt" then
                            error("UI hook blew up rendering c2's prompt")
                        end
                    end

                    local ok, err = pcall(State.set_pending_decision, { type = "c2_prompt", callback = function() end })

                    assert.is_true(ok, "set_pending_decision must never throw: " .. tostring(err))
                    assert.is_nil(State.pending_decision)
                    assert.is_not_nil(State._last_decision_drain_error)
                end
            )

            it(
                "mirrors combat.lua's on_damage_about_to_be_dealt drain (each continuation pcall'd, advance "
                    .. "on failure, combat.lua:556): a throwing hook must not make the next continuation run "
                    .. "TWICE -- once from advance-on-failure, once more when the still-pending prompt is "
                    .. "later answered and its callback calls done()",
                function()
                    State._on_pending_decision = function(d)
                        if d.type == "c2_prompt" then
                            error("UI hook blew up rendering c2's prompt")
                        end
                    end

                    local c3_runs = 0
                    local continuations
                    local function drain(i)
                        if i > #continuations then
                            return
                        end
                        local ok = pcall(continuations[i], function()
                            drain(i + 1)
                        end)
                        if not ok then
                            drain(i + 1)
                        end
                    end
                    continuations = {
                        function(done)
                            done()
                        end,
                        function(done)
                            -- Same shape as Persist / Protection / Distract /
                            -- Martyr's Vexillum (effects/templates.lua:853,
                            -- :918, :1268; effects/legacies.lua:1292): raise a
                            -- decision from inside a continuation, resolved
                            -- later by the player. 2026-08-03 second re-audit
                            -- Item 1 Part B: the raiser wires on_refused =
                            -- done() so a render failure still advances the
                            -- chain instead of stalling it.
                            State.set_pending_decision({
                                type = "c2_prompt",
                                on_refused = function()
                                    done()
                                end,
                                callback = function()
                                    done()
                                end,
                            })
                        end,
                        function(done)
                            c3_runs = c3_runs + 1
                            done()
                        end,
                    }

                    drain(1)

                    -- 2026-08-03 second re-audit: the FIRST remediation pass
                    -- (set_pending_decision swallowing the hook throw and
                    -- clearing the slot) closed the double-application bug
                    -- above but over-shot -- with no on_refused wired, c3 ran
                    -- ZERO times: the raiser got no signal at all, so a
                    -- continuation whose done() lives only inside the
                    -- decision callback never called it, and the chain
                    -- stalled. That "c3_runs == 0" assertion used to live
                    -- here labeled "Fixed behavior" -- it was not; it was the
                    -- stall this task's Item 1 exists to close. With
                    -- on_refused wired (Part B) and invoked from BOTH throw
                    -- paths (Part A), the render failure now drives done()
                    -- exactly once, so c3 runs EXACTLY once: not 0 (frozen
                    -- chain), not 2 (the original double-application bug).
                    assert.are.equal(1, c3_runs)
                    assert.is_nil(State.pending_decision)
                end
            )

            it(
                "mirrors combat.lua's on_lethal_damage drain (combat.lua:531, identical advance-on-failure "
                    .. "shape): a throwing hook still drives the next continuation EXACTLY once via on_refused",
                function()
                    State._on_pending_decision = function(d)
                        if d.type == "c2_prompt" then
                            error("UI hook blew up rendering c2's prompt")
                        end
                    end

                    local c3_runs = 0
                    local continuations
                    local function drain(i)
                        if i > #continuations then
                            return
                        end
                        local ok = pcall(continuations[i], function()
                            drain(i + 1)
                        end)
                        if not ok then
                            drain(i + 1)
                        end
                    end
                    continuations = {
                        function(done)
                            done()
                        end,
                        function(done)
                            State.set_pending_decision({
                                type = "c2_prompt",
                                on_refused = function()
                                    done()
                                end,
                                callback = function()
                                    done()
                                end,
                            })
                        end,
                        function(done)
                            c3_runs = c3_runs + 1
                            done()
                        end,
                    }

                    drain(1)

                    assert.are.equal(1, c3_runs)
                    assert.is_nil(State.pending_decision)
                end
            )

            it(
                "mirrors process_defeat's on_unit_defeated drain (combat.lua:1079, identical advance-on-failure "
                    .. "shape): a throwing hook still drives the next continuation EXACTLY once via on_refused",
                function()
                    State._on_pending_decision = function(d)
                        if d.type == "c2_prompt" then
                            error("UI hook blew up rendering c2's prompt")
                        end
                    end

                    local c3_runs = 0
                    local continuations
                    local function drain(i)
                        if i > #continuations then
                            return
                        end
                        local ok = pcall(continuations[i], function()
                            drain(i + 1)
                        end)
                        if not ok then
                            drain(i + 1)
                        end
                    end
                    continuations = {
                        function(done)
                            done()
                        end,
                        function(done)
                            State.set_pending_decision({
                                type = "c2_prompt",
                                on_refused = function()
                                    done()
                                end,
                                callback = function()
                                    done()
                                end,
                            })
                        end,
                        function(done)
                            c3_runs = c3_runs + 1
                            done()
                        end,
                    }

                    drain(1)

                    assert.are.equal(1, c3_runs)
                    assert.is_nil(State.pending_decision)
                end
            )
        end
    )

    describe("Re-audit Item 4: resolve_decision must drain the queue even when the callback fails", function()
        it("a throwing callback still promotes the next queued entry instead of stranding it", function()
            local shown = {}
            State._on_pending_decision = function(d)
                table.insert(shown, d.type)
            end

            State.set_pending_decision({
                type = "first",
                callback = function()
                    error("callback blew up")
                end,
            })
            State.enqueue_decision({ type = "queued", callback = function() end })
            assert.are.equal(1, #State._decision_queue) -- "first" still occupies the slot

            local ok = pcall(State.resolve_decision, "choice")

            assert.is_true(ok, "resolve_decision must never throw")
            assert.is_not_nil(State._last_decision_drain_error)
            assert.is_true(tostring(State._last_decision_drain_error):find("callback blew up", 1, true) ~= nil)
            assert.is_not_nil(State.pending_decision, "the queued entry must have been promoted")
            assert.are.equal("queued", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
        end)

        it("a nil callback is treated as a failure (not a crash) and still drains the queue", function()
            State._on_pending_decision = function() end
            State.pending_decision = { type = "no_callback" } -- callback deliberately omitted
            table.insert(State._decision_queue, { type = "queued", callback = function() end })

            local ok = pcall(State.resolve_decision, "choice")

            assert.is_true(ok, "resolve_decision must never throw")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("queued", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
        end)
    end)

    describe(
        "Re-audit Item 5: enqueue_decision must not throw on a malformed entry or a failing auto-resolve",
        function()
            it("refuses a non-table entry instead of throwing, and leaves the queue/latch clean", function()
                local ok = pcall(State.enqueue_decision, "not_a_table")

                assert.is_true(ok, "enqueue_decision must never throw on a malformed entry")
                assert.are.equal(0, #State._decision_queue)
                assert.is_nil(State.pending_decision)
                assert.is_not_nil(State._last_decision_drain_error)
            end)

            it("refuses a nil entry the same way", function()
                local ok = pcall(State.enqueue_decision, nil)

                assert.is_true(ok, "enqueue_decision must never throw on a nil entry")
                assert.are.equal(0, #State._decision_queue)
            end)

            it("still enqueues/promotes a well-formed entry normally after refusing junk", function()
                pcall(State.enqueue_decision, "not_a_table")

                State.enqueue_decision({ type = "good", callback = function() end })

                assert.is_not_nil(State.pending_decision)
                assert.are.equal("good", State.pending_decision.type)
            end)

            it(
                "the auto-resolver branch is throw-safe: a throwing revalidate does not escape enqueue_decision",
                function()
                    State._decision_auto_resolver = function()
                        return true
                    end

                    local ok = pcall(State.enqueue_decision, {
                        type = "auto_boom",
                        revalidate = function()
                            error("revalidate blew up under auto-resolve")
                        end,
                        callback = function() end,
                    })

                    -- State.init() (the top-level before_each) does not reset this
                    -- test hook -- reset it explicitly or it leaks into every later
                    -- test in the file, same as the pre-existing "decision system"
                    -- specs above already do.
                    State._decision_auto_resolver = nil

                    assert.is_true(ok, "enqueue_decision must never throw out of the auto-resolver path")
                    assert.is_not_nil(State._last_decision_drain_error)
                end
            )

            it(
                "the auto-resolver branch is throw-safe: a throwing callback does not escape enqueue_decision",
                function()
                    State._decision_auto_resolver = function()
                        return "choice"
                    end

                    local ok = pcall(State.enqueue_decision, {
                        type = "auto_boom2",
                        callback = function()
                            error("callback blew up under auto-resolve")
                        end,
                    })

                    State._decision_auto_resolver = nil

                    assert.is_true(ok, "enqueue_decision must never throw out of the auto-resolver path")
                    assert.is_not_nil(State._last_decision_drain_error)
                end
            )
        end
    )

    describe(
        "Re-audit Item 6: the same-pass promotion guard is keyed by a monotonic pass id stamped on the "
            .. "entry, not a shared table that a leaked reference can grow forever",
        function()
            -- Found while verifying the second re-audit's own specs under
            -- busted --shuffle: the regression-pin test below sets
            -- State._on_pending_decision with real side effects (re-raises
            -- and resolves a decision whenever type == "a") and never reset
            -- it, so under an unlucky shuffle order it silently corrupted a
            -- LATER test that also uses type "a" (several do, in this file).
            after_each(function()
                State._on_pending_decision = nil
            end)

            it("stamps a promoted entry with the current pass id, and the tracking field is never a table", function()
                local entry = { type = "a", callback = function() end }
                State.enqueue_decision(entry)

                assert.is_not_nil(entry._drain_pass_id)
                assert.are.equal(State._drain_pass_id, entry._drain_pass_id)
                assert.is_not.equal("table", type(State._decision_drain_promoted))
            end)

            it(
                "re-enqueuing the SAME entry object in a later, cleanly-separate pass promotes it again "
                    .. "(the pass id has moved on -- a table-keyed guard would also need a torn-down "
                    .. "reference to achieve this, which is exactly the leak this item removes)",
                function()
                    local entry = { type = "a", callback = function() end }
                    State.enqueue_decision(entry)
                    local first_pass_id = entry._drain_pass_id
                    State.resolve_decision("done") -- pass ends cleanly

                    entry.callback = function() end
                    State.enqueue_decision(entry)

                    assert.is_not_nil(State.pending_decision)
                    assert.are.equal("a", State.pending_decision.type)
                    assert.are_not.equal(first_pass_id, entry._drain_pass_id)
                end
            )

            it("a stuck/leaked pass marker does not misattribute a fresh, never-before-seen entry", function()
                -- Simulate the exact leak this item is proven against: a
                -- pass that never reached its own cleanup (a CLR NRE
                -- bypassing pcall mid-promote leaves the "pass active"
                -- marker permanently non-nil -- see the doc block on
                -- _drain_decision_queue). A entry that was never stamped
                -- must still promote normally.
                State._decision_drain_promoted = true -- ghost: a pass that "never closed"

                local fresh = { type = "fresh", callback = function() end }
                State.enqueue_decision(fresh)

                assert.is_not_nil(State.pending_decision)
                assert.are.equal("fresh", State.pending_decision.type)
            end)

            it(
                "still prevents the same entry from being promoted twice within one drain pass "
                    .. "(regression pin: the 51x rescue-loop guard, moved from a table to the pass id)",
                function()
                    local a_shown = 0
                    State._on_pending_decision = function(d)
                        if d.type ~= "a" then
                            return
                        end
                        a_shown = a_shown + 1
                        State.set_pending_decision({ type = "p", callback = function() end })
                        State.resolve_decision("p_choice") -- synchronous, re-enters the drain
                    end

                    State.enqueue_decision({
                        type = "a",
                        rescue_on_clobber = true,
                        callback = function() end,
                    })

                    assert.are.equal(1, a_shown)
                    assert.are.equal(0, #State._decision_queue)
                    assert.is_nil(State.pending_decision)
                    assert.is_false(State._draining_decision_queue)
                end
            )
        end
    )

    -- =========================================================
    -- Item 5: State.clear_pending_decision -- the one correct way to
    -- abandon State.pending_decision without going through
    -- State.resolve_decision (a direct `State.pending_decision = nil`
    -- leaves a stale _queued = true on the outgoing entry, which a later
    -- displacement can spuriously "rescue").
    -- =========================================================
    describe("clear_pending_decision", function()
        it("nils pending_decision and clears _queued on the outgoing entry", function()
            local entry = { type = "x", callback = function() end }
            State.enqueue_decision(entry) -- promoted immediately: _queued = true
            assert.is_true(entry._queued)

            State.clear_pending_decision()

            assert.is_nil(State.pending_decision)
            assert.is_nil(entry._queued)
        end)

        it("is a safe no-op when nothing is pending", function()
            State.clear_pending_decision()
            assert.is_nil(State.pending_decision)
        end)

        it("prevents a stale _queued flag from being spuriously rescued by a later displacement", function()
            local entry = { type = "x", rescue_on_clobber = true, callback = function() end }
            State.enqueue_decision(entry)
            State.clear_pending_decision()

            -- The same table gets reused directly (not via the queue) later
            -- -- this must be treated as a plain raise, not a rescue
            -- candidate, even though rescue_on_clobber is still set.
            State.set_pending_decision(entry)
            State.set_pending_decision({ type = "y", callback = function() end })

            assert.are.equal("y", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
        end)

        -- 2026-08-04 sweep Item 3: _resolved / _refused are the SAME kind of
        -- per-life bookkeeping as _queued / _drain_pass_id -- both siblings
        -- are cleared here precisely because decision-table reuse is a
        -- supported path (the spec above). Leaving _resolved / _refused
        -- stale means a reused table's NEXT life can have its legitimate
        -- on_refused (stale _resolved) or its legitimate callback (stale
        -- _refused) silently suppressed by a flag from a PRIOR life.
        it("clears _resolved and _refused on the outgoing entry, alongside _queued", function()
            local entry = { type = "x", _resolved = true, _refused = true, callback = function() end }
            State.pending_decision = entry

            State.clear_pending_decision()

            assert.is_nil(State.pending_decision)
            assert.is_nil(entry._resolved, "a reused table's stale _resolved must not survive past this life")
            assert.is_nil(entry._refused, "a reused table's stale _refused must not survive past this life")
        end)
    end)

    -- =========================================================
    -- 2026-08-03 second re-audit: one BLOCKER + three follow-ons, all
    -- sharing the same root cause -- the FIRST remediation pass made
    -- set_pending_decision swallow a throwing UI hook and clear the slot,
    -- which closed the S19 double-advance but over-shot: the raiser got no
    -- signal at all, so a continuation that calls done() ONLY from inside
    -- its decision callback never called it, and the whole chain stalled
    -- (c3 == 0). Acceptance criterion for every spec below: the next
    -- continuation must run EXACTLY ONCE -- not 2 (double-application), not
    -- 0 (frozen chain).
    -- =========================================================

    describe(
        "2026-08-03 second re-audit Item 1: on_refused fires on BOTH failure paths, before the slot is cleared",
        function()
            -- Several specs below set State._on_pending_decision directly
            -- (bypassing onLoad's real hook) to force the throw path. Reset
            -- it after every test -- State.init() (the top-level before_each)
            -- does not touch this field, and a leaked hook with real side
            -- effects (not just these specs' throw-on-a-specific-type shape)
            -- can silently corrupt an unrelated LATER test under
            -- busted --shuffle (proven: this exact leak, pre-existing
            -- elsewhere in this file, flipped the "rescue rule" spec above).
            after_each(function()
                State._on_pending_decision = nil
            end)

            -- 2026-08-03 THIRD re-audit Item 1c superseded this test's
            -- ordering claim: on_refused running WHILE the decision still
            -- occupies the slot turned out to be the bug, not the fix -- a
            -- resolve_decision nested inside on_refused's own done() cascade
            -- (the normal shape for every defer-pattern raiser here) could
            -- find this same unrenderable "ghost" decision still slotted and
            -- resolve it a second time (see the "third re-audit Item 1c"
            -- describe block above for the full failure mode and its own
            -- regression pins). The slot is now cleared BEFORE on_refused
            -- fires; updated here to assert the corrected ordering instead
            -- of the ordering that produced the bug.
            it(
                "set_pending_decision's own hook-throw branch clears the slot BEFORE invoking on_refused "
                    .. "(2026-08-03 third re-audit Item 1c)",
                function()
                    State._on_pending_decision = function(d)
                        if d.type == "boom" then
                            error("hook exploded")
                        end
                    end

                    local refused_with
                    local slot_during_refusal
                    State.set_pending_decision({
                        type = "boom",
                        on_refused = function(d)
                            refused_with = d
                            slot_during_refusal = State.pending_decision
                        end,
                        callback = function() end,
                    })

                    assert.is_not_nil(refused_with, "on_refused must run")
                    assert.are.equal("boom", refused_with.type)
                    assert.is_nil(slot_during_refusal, "the slot must already be cleared by the time on_refused runs")
                    assert.is_nil(State.pending_decision, "the slot must still be clear afterward")
                end
            )

            it(
                "a throwing on_refused does not escape set_pending_decision (pcall'd, per its NEVER THROWS contract)",
                function()
                    State._on_pending_decision = function(d)
                        if d.type == "boom" then
                            error("hook exploded")
                        end
                    end

                    local ok = pcall(State.set_pending_decision, {
                        type = "boom",
                        on_refused = function()
                            error("on_refused itself blew up")
                        end,
                        callback = function() end,
                    })

                    assert.is_true(ok, "set_pending_decision must never throw, even when on_refused itself throws")
                    assert.is_nil(State.pending_decision)
                end
            )

            it("does not call on_refused when the hook succeeds and the decision later resolves normally", function()
                State._on_pending_decision = function() end -- always succeeds
                local refused_called = false
                local resolved_called = false
                State.set_pending_decision({
                    type = "fine",
                    on_refused = function()
                        refused_called = true
                    end,
                    callback = function()
                        resolved_called = true
                    end,
                })

                State.resolve_decision("choice")

                assert.is_false(refused_called, "on_refused must not fire on a successful render + normal resolution")
                assert.is_true(resolved_called)
            end)

            it(
                "the drain's own promote-call failure (ok2 == false) also invokes on_refused before its "
                    .. "identity-guarded clear",
                function()
                    -- Reachable in production when set_pending_decision itself
                    -- throws as a whole (e.g. the pre-Item-4 non-table crash at
                    -- clear_pending_decision, or any other escape from its own
                    -- pcall'd hook call). Stubbed here so this spec targets the
                    -- DRAIN's own branch (_drain_decision_queue, the
                    -- `pcall(State.set_pending_decision, entry)` call) directly,
                    -- independent of exactly which internal path throws.
                    local refused_with
                    local original = State.set_pending_decision
                    State.set_pending_decision = function(d)
                        error("set_pending_decision blew up for " .. tostring(d and d.type))
                    end

                    local ok = pcall(State.enqueue_decision, {
                        type = "will_fail",
                        on_refused = function(d)
                            refused_with = d
                        end,
                        callback = function() end,
                    })

                    State.set_pending_decision = original

                    assert.is_true(ok, "enqueue_decision (and the drain it triggers) must never throw")
                    assert.is_not_nil(refused_with, "on_refused must run from the drain's own ok2==false branch")
                    assert.are.equal("will_fail", refused_with.type)
                    assert.is_nil(State.pending_decision)
                end
            )
        end
    )

    describe(
        "2026-08-03 second re-audit Item 2: set_pending_decision's hook-throw clear must re-drain the queue",
        function()
            after_each(function()
                State._on_pending_decision = nil
            end)

            it(
                "PROVEN scenario: a live (non-queued) prompt + 1 queued entry, then a direct displacing raise "
                    .. "whose hook throws -- the queued entry must be promoted, not stranded behind the cleared slot",
                function()
                    State._on_pending_decision = function(d)
                        if d.type == "boom" then
                            error("boom hook exploded")
                        end
                    end

                    -- A live prompt, raised directly (not via the queue).
                    State.set_pending_decision({ type = "live", callback = function() end })
                    -- One entry parked behind it, seeded directly (mirrors the
                    -- other low-level specs in this file that poke the queue
                    -- table directly rather than going through enqueue_decision).
                    table.insert(State._decision_queue, { type = "queued_survivor", callback = function() end })

                    -- The displacing raise whose hook throws.
                    State.set_pending_decision({ type = "boom", callback = function() end })

                    assert.is_not_nil(State.pending_decision, "the queued entry must have been promoted, not stranded")
                    assert.are.equal("queued_survivor", State.pending_decision.type)
                    assert.are.equal(0, #State._decision_queue)
                end
            )

            it("is a safe no-op when the queue is empty (the drain call has nothing to promote)", function()
                State._on_pending_decision = function(d)
                    if d.type == "boom" then
                        error("boom hook exploded")
                    end
                end

                local ok = pcall(State.set_pending_decision, { type = "boom", callback = function() end })

                assert.is_true(ok)
                assert.is_nil(State.pending_decision)
                assert.are.equal(0, #State._decision_queue)
            end)
        end
    )

    -- =========================================================
    -- 2026-08-03 THIRD re-audit: on_refused could fire TWICE (a decision
    -- resolved inline from inside a throwing hook, then refused again), the
    -- refusal ordering left a ghost decision resolvable a second time, the
    -- DROP branch (a plain displaced queued entry) leaked the same-pass
    -- promotion stamp the other two clear sites were already fixed for, and
    -- the hook-throw re-drain was nested inside the identity guard instead
    -- of running unconditionally. Acceptance criterion for every spec below:
    -- the mutual-exclusion invariant the raiser comments assert ("on_refused
    -- and callback are mutually exclusive... done() fires EXACTLY once
    -- either way") must actually hold.
    -- =========================================================

    describe("2026-08-03 third re-audit Item 1a: State.resolve_decision marks the decision _resolved", function()
        it("stamps decision._resolved = true once the callback has run", function()
            local d = { type = "x", callback = function() end }
            State.set_pending_decision(d)

            assert.is_nil(d._resolved, "must not be marked resolved before resolve_decision runs")

            State.resolve_decision("choice")

            assert.is_true(d._resolved)
        end)
    end)

    describe(
        "2026-08-03 third re-audit Item 1b: on_refused must not fire for a decision whose hook resolved it "
            .. "INLINE before throwing on the way back out (the UI_Decision._show_die_roll / "
            .. "Combat.await_player_roll forced-override shape)",
        function()
            after_each(function()
                State._on_pending_decision = nil
            end)

            it(
                "set_pending_decision's own hook-throw branch: callback fires exactly once, on_refused not at all",
                function()
                    local refused_count = 0
                    local resolved_count = 0
                    State._on_pending_decision = function(d)
                        if d.type ~= "inline_resolve_then_boom" then
                            return
                        end
                        -- Inline-resolve exactly as UI_Decision._show_die_roll
                        -- does via Combat.await_player_roll's forced-override
                        -- (Combat._die_override set) callback, which calls
                        -- State.resolve_decision synchronously from inside
                        -- this very hook call -- then some LATER statement in
                        -- the same handler throws on the way back out.
                        State.resolve_decision("die_value")
                        error("boom after inline resolve")
                    end

                    State.set_pending_decision({
                        type = "inline_resolve_then_boom",
                        on_refused = function()
                            refused_count = refused_count + 1
                        end,
                        callback = function()
                            resolved_count = resolved_count + 1
                        end,
                    })

                    assert.are.equal(1, resolved_count, "the callback must fire exactly once (the inline resolve)")
                    assert.are.equal(0, refused_count, "on_refused must NOT fire -- the decision was already resolved")
                end
            )

            it("the drain's own ok2==false branch: same mutual-exclusion guard", function()
                local refused_count = 0
                local resolved_count = 0
                local entry = {
                    type = "will_inline_resolve",
                    on_refused = function()
                        refused_count = refused_count + 1
                    end,
                    callback = function()
                        resolved_count = resolved_count + 1
                    end,
                }

                local original = State.set_pending_decision
                State.set_pending_decision = function(d)
                    if d == entry then
                        -- Simulate an inline resolve happening from somewhere
                        -- inside set_pending_decision's own call chain (its
                        -- exact source doesn't matter to this branch -- only
                        -- that the entry table was resolved before
                        -- set_pending_decision itself reports failure).
                        State.pending_decision = d
                        State.resolve_decision("inline_choice")
                        error("set_pending_decision blew up for " .. tostring(d.type))
                    end
                    return original(d)
                end

                local ok = pcall(State.enqueue_decision, entry)

                State.set_pending_decision = original

                assert.is_true(ok, "enqueue_decision (and the drain it triggers) must never throw")
                assert.are.equal(1, resolved_count, "the callback must fire exactly once (the inline resolve)")
                assert.are.equal(0, refused_count, "on_refused must NOT fire -- the entry was already resolved")
            end)
        end
    )

    describe(
        "2026-08-03 third re-audit Item 1c: the slot must be cleared BEFORE on_refused fires, not after -- "
            .. "otherwise a resolve_decision nested inside on_refused's own done() cascade can re-target and "
            .. "re-resolve the same refused ghost decision",
        function()
            after_each(function()
                State._on_pending_decision = nil
            end)

            it("set_pending_decision's hook-throw branch: the ghost decision's callback never fires", function()
                local ghost_callback_calls = 0
                local d = {
                    type = "ghost",
                    on_refused = function()
                        -- Simulate a downstream done() cascade (e.g. Persist's
                        -- on_refused calling done(), which chains into more
                        -- continuation code) that ends up calling
                        -- State.resolve_decision again. If the slot still held
                        -- this SAME refused decision, this would wrongly
                        -- re-resolve it.
                        State.resolve_decision("nested_choice")
                    end,
                    callback = function()
                        ghost_callback_calls = ghost_callback_calls + 1
                    end,
                }
                State._on_pending_decision = function(dd)
                    if dd.type == "ghost" then
                        error("unrenderable")
                    end
                end

                State.set_pending_decision(d)

                assert.are.equal(
                    0,
                    ghost_callback_calls,
                    "the ghost decision's callback must never fire -- it was refused, not resolved"
                )
                assert.is_nil(State.pending_decision)
            end)

            it("the drain's own ok2==false branch: same ordering guard", function()
                local ghost_callback_calls = 0
                local slot_during_refusal = "not captured"
                local entry = {
                    type = "ghost2",
                    on_refused = function()
                        -- 2026-08-04 sweep Item 4: capture the slot directly
                        -- (mirrors the "boom" spec's slot_during_refusal
                        -- above) -- this is what actually pins the ordering.
                        -- The nested resolve_decision alone does NOT: entry.
                        -- _refused is already set before on_refused runs
                        -- EITHER way, so resolve_decision's own mutual-
                        -- exclusion guard (Item 1b) suppresses
                        -- ghost_callback_calls regardless of clear-before-vs-
                        -- after ordering -- that assertion alone would pass
                        -- even against reverted (clear-after) code.
                        slot_during_refusal = State.pending_decision
                        State.resolve_decision("nested_choice")
                    end,
                    callback = function()
                        ghost_callback_calls = ghost_callback_calls + 1
                    end,
                }

                local original = State.set_pending_decision
                State.set_pending_decision = function(d)
                    if d == entry then
                        -- 2026-08-04 sweep Item 4: without this assignment,
                        -- State.pending_decision is NEVER entry (the real
                        -- promotion inside `original(d)` never runs), so the
                        -- drain's `State.pending_decision == entry` identity
                        -- guard below is never true and its clear branch is
                        -- never exercised -- the exact vacuous-spec bug this
                        -- fix closes. Mirrors the Item-1b drain spec above.
                        State.pending_decision = d
                        error("set_pending_decision blew up for " .. tostring(d.type))
                    end
                    return original(d)
                end

                local ok = pcall(State.enqueue_decision, entry)
                State.set_pending_decision = original

                assert.is_true(ok)
                assert.is_nil(
                    slot_during_refusal,
                    "the slot must already be cleared by the time on_refused runs (clear BEFORE refuse)"
                )
                assert.are.equal(0, ghost_callback_calls, "the ghost entry's callback must never fire")
                assert.is_nil(State.pending_decision)
            end)
        end
    )

    describe(
        "2026-08-03 third re-audit Item 3: set_pending_decision's clobber-DROP branch (a plain, non-rescued "
            .. "displaced queued entry) must also clear the same-pass promotion stamp",
        function()
            it("clears displaced._drain_pass_id when the displaced entry is dropped, not rescued", function()
                State._decision_drain_promoted = true -- ghost: freeze the pass id (mirrors the leaked-marker spec)

                local victim = { type = "victim", callback = function() end }
                State.enqueue_decision(victim) -- promotes inline, stamped with the frozen pass id
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("victim", State.pending_decision.type)
                assert.is_not_nil(victim._drain_pass_id)

                -- A plain (non-rescuing) displacement: victim was promoted
                -- from the queue (`_queued` true) but did not opt into
                -- rescue_on_clobber, so it is dropped.
                State.set_pending_decision({ type = "displacer", callback = function() end })

                assert.is_nil(victim._drain_pass_id, "the DROP branch must clear _drain_pass_id (Item 3)")
            end)

            -- 2026-08-04 sweep Item 3: _resolved / _refused are the same kind
            -- of per-life bookkeeping as _queued / _drain_pass_id -- see the
            -- clear_pending_decision spec above for why leaving them stale
            -- is dangerous for a reused table.
            it(
                "clears displaced._resolved and displaced._refused when the displaced entry is dropped, not rescued",
                function()
                    local victim = { type = "victim", _resolved = true, _refused = true, callback = function() end }
                    State.enqueue_decision(victim) -- promotes inline, _queued = true

                    -- A plain (non-rescuing) displacement: victim was promoted
                    -- from the queue (`_queued` true) but did not opt into
                    -- rescue_on_clobber, so it is dropped.
                    State.set_pending_decision({ type = "displacer", callback = function() end })

                    assert.is_nil(victim._resolved, "the DROP branch must clear a stale _resolved (Item 3)")
                    assert.is_nil(victim._refused, "the DROP branch must clear a stale _refused (Item 3)")
                end
            )

            it(
                "a dropped entry is promotable again within the SAME still-open (leaked-marker) pass, "
                    .. "instead of being silently and permanently lost",
                function()
                    State._decision_drain_promoted = true -- ghost: freeze the pass id for the whole test

                    local victim = { type = "victim", callback = function() end }
                    State.enqueue_decision(victim)
                    State.set_pending_decision({ type = "displacer", callback = function() end })

                    -- Clear the displacer (simulates it resolving) and
                    -- re-queue the SAME victim table, still within the same
                    -- frozen pass.
                    State.pending_decision = nil
                    victim.callback = function() end
                    State.enqueue_decision(victim)

                    assert.is_not_nil(
                        State.pending_decision,
                        "victim must be promotable again after being dropped, not permanently stranded"
                    )
                    assert.are.equal("victim", State.pending_decision.type)
                end
            )

            it(
                "does NOT clear the stamp on the rescue_on_clobber re-insert path -- unchanged behavior, "
                    .. "still stops the 51x rescue-loop",
                function()
                    local entry = { type = "r3", rescue_on_clobber = true, callback = function() end }
                    State.enqueue_decision(entry)
                    local stamped = entry._drain_pass_id
                    assert.is_not_nil(stamped)

                    State.set_pending_decision({ type = "displacer2", callback = function() end })

                    assert.are.equal(stamped, entry._drain_pass_id, "the rescue path must not clear the stamp")
                    assert.are.equal(1, #State._decision_queue)
                end
            )
        end
    )

    describe(
        "2026-08-03 third re-audit Item 4: the hook-throw re-drain must run unconditionally, not nested "
            .. "inside the identity guard",
        function()
            after_each(function()
                State._on_pending_decision = nil
            end)

            it(
                "a hook that clears pending_decision itself before throwing must not strand the queue -- the "
                    .. "re-drain has to run even though the identity guard does not fire",
                function()
                    State._on_pending_decision = function(d)
                        if d.type == "self_clearing_boom" then
                            State.pending_decision = nil -- hook "recovers" by clearing the slot itself
                            error("boom after self-clear")
                        end
                    end

                    table.insert(State._decision_queue, { type = "queued_survivor", callback = function() end })

                    State.set_pending_decision({ type = "self_clearing_boom", callback = function() end })

                    assert.is_not_nil(State.pending_decision, "the queued entry must have been promoted, not stranded")
                    assert.are.equal("queued_survivor", State.pending_decision.type)
                end
            )

            it("does not clobber a hook's own recovery promotion (identity guard on the clear still holds)", function()
                State._on_pending_decision = function(d)
                    if d.type == "self_recovering_boom" then
                        State.set_pending_decision({ type = "recovery_prompt", callback = function() end })
                        error("boom after self-recovery")
                    end
                end

                State.set_pending_decision({ type = "self_recovering_boom", callback = function() end })

                assert.is_not_nil(State.pending_decision)
                assert.are.equal("recovery_prompt", State.pending_decision.type)
            end)
        end
    )

    describe(
        "2026-08-03 second re-audit Item 3: the same-pass promotion guard must not permanently freeze once "
            .. "a pass marker leaks -- the stamp must be cleared wherever an entry leaves the slot for good",
        function()
            after_each(function()
                State._on_pending_decision = nil
            end)

            it(
                "clear_pending_decision (via resolve_decision) clears the promoted-this-pass stamp, so a "
                    .. "re-queue under a STILL-leaked marker is not silently dropped forever",
                function()
                    -- PROVEN pre-fix: State._drain_pass_id is bumped ONLY
                    -- inside "if owns_pass then" (State._drain_decision_
                    -- queue), and owns_pass is (State._decision_drain_
                    -- promoted == nil) -- the very marker whose pcall-
                    -- bypassing leak this guard exists to survive. Seed
                    -- exactly that leaked state (as if some earlier pass's
                    -- `owns_pass` cleanup never ran) and prove the pass id
                    -- stays frozen for the rest of the session -- without
                    -- this fix, that freeze silently drops every entry that
                    -- gets re-queued after being promoted once.
                    State._decision_drain_promoted = true -- leaked marker
                    local frozen_pass_id = State._drain_pass_id

                    local e = { type = "e", callback = function() end }
                    State.enqueue_decision(e) -- promotes; stamped with the frozen pass id
                    assert.are.equal(frozen_pass_id, e._drain_pass_id)

                    State.resolve_decision("done")
                    assert.is_nil(e._drain_pass_id, "resolve_decision must clear the stamp when e leaves for good")

                    e.callback = function() end
                    State.enqueue_decision(e)
                    assert.is_not_nil(State.pending_decision, "e must promote again, not be silently dropped")
                    assert.are.equal("e", State.pending_decision.type)

                    -- A second, never-before-seen entry must ALSO survive
                    -- its own resolve + re-queue cycle under the same
                    -- still-leaked marker -- the bug is not specific to
                    -- reusing "e".
                    State.resolve_decision("done2")
                    local f = { type = "f", callback = function() end }
                    State.enqueue_decision(f)
                    assert.are.equal("f", State.pending_decision.type)

                    State.resolve_decision("done3")
                    f.callback = function() end
                    State.enqueue_decision(f)
                    assert.is_not_nil(State.pending_decision, "f must promote again on its OWN re-queue too")
                    assert.are.equal("f", State.pending_decision.type)
                end
            )

            it("resolve_decision clears the promoted-this-pass stamp (second clear site, same fix)", function()
                State._decision_drain_promoted = true
                local e = { type = "e2", callback = function() end }
                State.enqueue_decision(e)
                assert.is_not_nil(e._drain_pass_id)

                State.resolve_decision("choice")

                assert.is_nil(e._drain_pass_id)
            end)

            it(
                "does NOT clear the stamp on the rescue_on_clobber re-insert path -- that stamp is what stops "
                    .. "the 51x rescue-loop from re-promoting the same entry within one pass",
                function()
                    local entry = { type = "r", rescue_on_clobber = true, callback = function() end }
                    State.enqueue_decision(entry) -- promotes, stamped
                    local stamped = entry._drain_pass_id
                    assert.is_not_nil(stamped)

                    -- Displace it: rescue_on_clobber + no revalidate (always
                    -- valid) pushes it back onto the queue HEAD instead of
                    -- dropping it -- and that path must NOT go through
                    -- clear_pending_decision or resolve_decision.
                    State.set_pending_decision({ type = "displacer", callback = function() end })

                    assert.are.equal(stamped, entry._drain_pass_id, "the rescue path must not clear the stamp")
                    assert.are.equal(1, #State._decision_queue)
                    assert.are.equal(entry, State._decision_queue[1])
                end
            )

            it(
                "regression pin: the 51x rescue-loop guard still terminates after the stamp is cleared on "
                    .. "the two clear sites (not the rescue path)",
                function()
                    -- Unmodified from the existing Re-audit Item 6 regression
                    -- pin above -- repeated here under the second-re-audit
                    -- Item 3 heading so a reader auditing THIS item's fix
                    -- finds its own termination proof alongside it.
                    local a_shown = 0
                    State._on_pending_decision = function(d)
                        if d.type ~= "a" then
                            return
                        end
                        a_shown = a_shown + 1
                        State.set_pending_decision({ type = "p", callback = function() end })
                        State.resolve_decision("p_choice") -- synchronous, re-enters the drain
                    end

                    State.enqueue_decision({
                        type = "a",
                        rescue_on_clobber = true,
                        callback = function() end,
                    })

                    assert.are.equal(1, a_shown)
                    assert.are.equal(0, #State._decision_queue)
                    assert.is_nil(State.pending_decision)
                    assert.is_false(State._draining_decision_queue)
                end
            )
        end
    )

    describe(
        "2026-08-03 second re-audit Item 4: set_pending_decision must refuse a non-table entry, and both "
            .. "_queued / _drain_pass_id clears must be defensive",
        function()
            it("refuses a non-table decision_data instead of storing it and crashing later on clear/resolve", function()
                local ok = pcall(State.set_pending_decision, "not_a_table")

                assert.is_true(ok, "set_pending_decision must never throw on a malformed entry")
                assert.is_nil(State.pending_decision)
                assert.is_not_nil(State._last_decision_drain_error)
            end)

            it("refuses a nil decision_data the same way", function()
                local ok = pcall(State.set_pending_decision, nil)

                assert.is_true(ok)
                assert.is_nil(State.pending_decision)
            end)

            it("still accepts a well-formed decision normally after refusing junk", function()
                pcall(State.set_pending_decision, 5)

                State.set_pending_decision({ type = "good", callback = function() end })

                assert.is_not_nil(State.pending_decision)
                assert.are.equal("good", State.pending_decision.type)
            end)

            it("clear_pending_decision is defensive against a non-table pending_decision", function()
                -- Simulates junk that reached the slot via some path OTHER
                -- than set_pending_decision (a direct bypass assignment,
                -- exactly like several specs elsewhere in this file already
                -- do for other reasons) -- this must not crash indexing a
                -- primitive.
                State.pending_decision = 42

                local ok = pcall(State.clear_pending_decision)

                assert.is_true(ok, "clear_pending_decision must never throw on a non-table slot")
                assert.is_nil(State.pending_decision)
            end)

            it("resolve_decision is defensive against a non-table pending_decision", function()
                State.pending_decision = 42

                local ok = pcall(State.resolve_decision, "choice")

                assert.is_true(ok, "resolve_decision must never throw on a non-table slot")
                assert.is_nil(State.pending_decision)
            end)
        end
    )

    describe(
        "2026-08-03 second re-audit Item 5: set_pending_decision's auto-resolver branch must not throw either "
            .. "(mirrors enqueue_decision's already-hardened auto-resolver path)",
        function()
            it("a throwing auto-resolver does not escape set_pending_decision", function()
                State._decision_auto_resolver = function()
                    error("auto-resolver blew up")
                end

                local ok = pcall(State.set_pending_decision, { type = "auto_boom", callback = function() end })

                State._decision_auto_resolver = nil
                assert.is_true(ok, "set_pending_decision must never throw out of the auto-resolver path")
                assert.is_not_nil(State._last_decision_drain_error)
            end)

            it("a throwing callback under the auto-resolver does not escape set_pending_decision", function()
                State._decision_auto_resolver = function()
                    return "choice"
                end

                local ok = pcall(State.set_pending_decision, {
                    type = "auto_boom2",
                    callback = function()
                        error("callback blew up under auto-resolve")
                    end,
                })

                State._decision_auto_resolver = nil
                assert.is_true(ok, "set_pending_decision must never throw out of the auto-resolver path")
                assert.is_not_nil(State._last_decision_drain_error)
            end)

            it(
                "the auto-resolver branch still clears _queued so a promoted-then-auto-resolved entry is not "
                    .. "misread as still queued",
                function()
                    State._decision_auto_resolver = function()
                        return "choice"
                    end

                    local entry = { type = "auto_ok", callback = function() end }
                    -- Mark it as if it had just been popped/promoted by the
                    -- drain (State._drain_decision_queue's own promote step
                    -- does this immediately before calling set_pending_decision).
                    entry._queued = true

                    State.set_pending_decision(entry)

                    State._decision_auto_resolver = nil
                    assert.is_nil(entry._queued)
                end
            )
        end
    )

    -- =========================================================
    -- 2026-08-10: the auto-resolver recursion cap.
    --
    -- State.set_pending_decision resolves INLINE whenever
    -- State._decision_auto_resolver is set, and used to do so with no depth
    -- guard at all. So any answer the engine RECOGNISES but REJECTS, whose
    -- rejection branch re-raises the same prompt, recursed until MoonSharp's
    -- C stack gave out: measured on the shipped tree at 193 answers / 193
    -- chat lines to every seat, with the resulting "C stack overflow"
    -- swallowed into State._last_decision_drain_error. phases.lua's
    -- MAX_UNRECOGNISED_REPROMPTS bounds only the UNRECOGNISED branch --
    -- the 'undo' branch, a rejected 'end', the Frenzied gate and both
    -- Single Minded gates all re-prompt on answers that ARE recognised, so
    -- they were outside it. lua/test_harness.lua installs a resolver at
    -- ~20 sites, which makes this a live hazard for the in-TTS suite.
    --
    -- The cap is 24, chosen against measurement rather than taste: this
    -- suite's deepest LEGITIMATE inline nesting is 6 (whole-suite
    -- instrumentation of both auto-resolver branches over 3795 tests --
    -- setup_bid -> setup_bid_choice -> deployment_zone_choice, with
    -- action_select_unit chains reaching 5), so 24 is 4x the observed
    -- ceiling and still an order of magnitude under the 193 that overflowed.
    -- The 20-deep chain below is the guard-rail against tightening it too
    -- far.
    -- =========================================================
    describe("auto-resolver recursion cap", function()
        after_each(function()
            State._decision_auto_resolver = nil
        end)

        ---Drive the runaway: an auto-resolver whose answer is always rejected
        ---by a callback that re-raises the very same prompt. This is the
        ---shape of phases.lua's `undo` branch and of a rejected `end`.
        ---@return number calls How many times the resolver was consulted
        ---@return boolean ok Whether set_pending_decision stayed non-throwing
        local function run_runaway()
            local calls = 0
            local d
            d = {
                type = "recursive_prompt",
                callback = function()
                    -- Recognised, rejected, re-prompt -- unconditionally.
                    State.set_pending_decision(d)
                end,
            }
            State._decision_auto_resolver = function()
                calls = calls + 1
                return "undo"
            end
            local ok = pcall(State.set_pending_decision, d)
            return calls, ok
        end

        it("bounds a callback that re-raises its own prompt instead of running the C stack out", function()
            local calls, ok = run_runaway()

            assert.is_true(ok, "set_pending_decision must stay NEVER-THROWS through the cap")
            -- Exactly the cap: level 24 is consulted, and the raise made from
            -- inside its callback is the one refused.
            assert.are.equal(24, calls)
        end)

        it("leaves ONE beacon when the recursion cap trips, not one per level", function()
            local msgs = {}
            _G.printToAll = function(m) -- luacheck: ignore 122
                table.insert(msgs, tostring(m))
            end

            run_runaway()

            local hits = 0
            for _, m in ipairs(msgs) do
                if m:find("auto-resolve recursion", 1, true) then
                    hits = hits + 1
                end
            end
            assert.are.equal(1, hits, "expected a single give-up beacon, got " .. tostring(hits))
        end)

        it("records State._decision_gave_up so the bail-out is detectable without scraping chat", function()
            run_runaway()

            assert.are.equal("recursive_prompt", State._decision_gave_up)
            assert.are.equal("auto_resolve_depth", State._decision_gave_up_reason)
            assert.are.equal(1, State._decision_gave_up_count)
        end)

        it("fires on_decision_gave_up with the decision type on the payload", function()
            local seen = nil
            Events.on("on_decision_gave_up", function(payload)
                seen = payload
            end, { source_id = "state_spec_gave_up" })

            run_runaway()
            Events.off("state_spec_gave_up")

            assert.is_not_nil(seen)
            assert.are.equal("recursive_prompt", seen.type)
            assert.are.equal("auto_resolve_depth", seen.reason)
        end)

        it("bounds a recursion that alternates set_pending_decision and enqueue_decision", function()
            local calls = 0
            local d, e
            d = {
                type = "mixed_set",
                callback = function()
                    State.enqueue_decision(e)
                end,
            }
            e = {
                type = "mixed_enqueue",
                callback = function()
                    State.set_pending_decision(d)
                end,
            }
            State._decision_auto_resolver = function()
                calls = calls + 1
                return "again"
            end

            local ok = pcall(State.set_pending_decision, d)

            assert.is_true(ok)
            assert.is_true(calls >= 2, "the alternating chain must actually run before it is capped")
            assert.is_true(calls <= 24, "alternating auto-resolution recursed " .. tostring(calls) .. " levels")
        end)

        it("still resolves a legitimate 20-deep nested chain (this suite's measured ceiling is 6)", function()
            local deepest = 0
            local function raise(n)
                State.set_pending_decision({
                    type = "nested_" .. n,
                    callback = function()
                        deepest = n
                        if n < 20 then
                            raise(n + 1)
                        end
                    end,
                })
            end
            State._decision_auto_resolver = function()
                return "ok"
            end

            raise(1)

            assert.are.equal(20, deepest, "the cap must not bite a legitimate reaction-inside-reaction chain")
            assert.is_nil(State._decision_gave_up)
        end)

        it("unwinds its depth counter back to zero after a normal auto-resolved pass", function()
            State._decision_auto_resolver = function()
                return "ok"
            end

            State.set_pending_decision({ type = "plain", callback = function() end })

            assert.are.equal(0, State._auto_resolve_depth)
        end)

        it("unwinds its depth counter even when the callback throws", function()
            State._decision_auto_resolver = function()
                return "ok"
            end

            State.set_pending_decision({
                type = "thrower",
                callback = function()
                    error("callback blew up under auto-resolve")
                end,
            })

            assert.are.equal(0, State._auto_resolve_depth, "a throwing callback must not strand the depth counter")
        end)

        it("self-heals a depth counter stranded mid-stack once a different resolver is installed", function()
            -- Only a CLR NullReferenceException can skip the decrement (it
            -- bypasses pcall -- same caveat as the drain latch), but the cost
            -- of a stuck counter is that inline auto-resolution is dead for
            -- the rest of the session, i.e. every later in-TTS scenario. Each
            -- of test_harness.lua's ~20 sites installs a FRESH closure, so a
            -- resolver-identity check heals it at the next scenario without
            -- TestRunner.clear_decision_residue having to know about it.
            State._auto_resolve_depth = 999

            local calls = 0
            State._decision_auto_resolver = function()
                calls = calls + 1
                return "ok"
            end
            State.set_pending_decision({ type = "after_strand", callback = function() end })

            assert.are.equal(1, calls, "a stranded depth counter must not disable the harness permanently")
        end)

        it("State.init() clears the give-up signal and the depth counter", function()
            State._decision_gave_up = "stale_type"
            State._decision_gave_up_reason = "stale_reason"
            State._decision_gave_up_count = 7
            State._auto_resolve_depth = 5

            State.init()

            assert.is_nil(State._decision_gave_up)
            assert.is_nil(State._decision_gave_up_reason)
            assert.are.equal(0, State._decision_gave_up_count)
            assert.are.equal(0, State._auto_resolve_depth)
        end)

        it("keeps the give-up signal serialization-safe: scalars only, and out of State.serialize", function()
            State.note_decision_gave_up("some_type", "auto_resolve_depth")

            assert.are.equal("string", type(State._decision_gave_up))
            assert.are.equal("string", type(State._decision_gave_up_reason))
            assert.are.equal("number", type(State._decision_gave_up_count))
            -- Session diagnostics, exactly like State._last_decision_drain_error:
            -- they describe the ENGINE's health, not the game position, so they
            -- stay out of the save and out of undo/snapshot restore.
            local snap = State.serialize()
            assert.is_nil(snap._decision_gave_up)
            assert.is_nil(snap._decision_gave_up_reason)
            assert.is_nil(snap._decision_gave_up_count)
        end)

        it("note_decision_gave_up never throws, even when a give-up handler blows up", function()
            Events.on("on_decision_gave_up", function()
                error("give-up handler blew up")
            end, { source_id = "state_spec_gave_up_boom" })

            local ok = pcall(State.note_decision_gave_up, "boom_type", "auto_resolve_depth")
            Events.off("state_spec_gave_up_boom")

            assert.is_true(ok, "the give-up signal is raised from NEVER-THROWS paths")
            assert.are.equal("boom_type", State._decision_gave_up)
        end)
    end)
end)

-- =========================================================
-- State.set_hot_seat -- the pure setter half of hot-seat detection.
--
-- Every reader in lua/ui.lua tests the exact literal `State.hot_seat ==
-- false`, while Bridge.switch_seat_for_player tests `if not
-- State.hot_seat`. A nil stored here would satisfy the second and fail the
-- first: the seat-switch helper would treat the table as online play and
-- stop relocating the human, while the visibility layer would treat it as
-- hot seat and paint nothing per-seat. Normalizing on the way in is what
-- makes that split-brain state unrepresentable.
-- =========================================================
describe("State.set_hot_seat", function()
    before_each(function()
        State.init()
    end)

    it("stores an explicit false (the only value that turns the per-seat layer on)", function()
        assert.is_false(State.set_hot_seat(false))
        assert.is_false(State.hot_seat)
    end)

    it("stores true for true", function()
        State.set_hot_seat(false)
        assert.is_true(State.set_hot_seat(true))
        assert.is_true(State.hot_seat)
    end)

    it("normalizes nil (detection unavailable) to true, never nil", function()
        State.set_hot_seat(false)
        State.set_hot_seat(nil)
        -- is_true, not is_truthy: nil must not survive into the flag.
        assert.is_true(State.hot_seat)
    end)

    it("normalizes a non-boolean truthy value to true", function()
        State.set_hot_seat("yes")
        assert.is_true(State.hot_seat)
    end)

    it("round-trips a detected false through serialize/deserialize", function()
        -- Before a real writer existed, init() only ever stored true, so the
        -- serializer's hot_seat field could only ever carry true. Pin that a
        -- detected false actually survives a save.
        State.set_hot_seat(false)
        local data = State.serialize()
        State.init()
        assert.is_true(State.hot_seat)
        State.deserialize(data)
        assert.is_false(State.hot_seat)
    end)
end)

-- =========================================================
-- hot_seat is not part of the game position.
--
-- serialize() includes it (a genuine save/load restores it, then main.lua's
-- onLoad re-derives it from the live seat map -- see the round-trip spec
-- above). But push_undo/snapshot use the SAME serializer, and undo rewinds
-- the GAME POSITION, not who is sitting at the table.
--
-- The live failure: two humans -> hot_seat = false -> a player acts, so
-- push_undo snapshots false -> the second human leaves -> the seat callback
-- correctly recomputes true -> the remaining human presses Undo -> the
-- snapshot's stale false lands with one seat occupied, with no recompute and
-- no repaint behind it. Bridge.switch_seat_for_player's `if not
-- State.hot_seat` guard then early-returns for the rest of the session, so
-- the single human is never relocated between seats: their hand zone just
-- looks empty. Not an error -- a silently unplayable table.
-- =========================================================
describe("hot_seat survives an undo / snapshot restore", function()
    before_each(function()
        State.init()
    end)

    it("pop_undo restores the game position but NOT a stale hot_seat", function()
        -- Two humans at the table when the acting player commits an action.
        State.set_hot_seat(false)
        State.round = 3
        State.push_undo()

        -- The action happens, then the second human leaves and the seat
        -- callback (Bridge.refresh_hot_seat) correctly recomputes hot seat.
        State.round = 4
        State.set_hot_seat(true)

        assert.is_true(State.pop_undo())
        -- The undo itself must still have done its job...
        assert.are.equal(3, State.round, "precondition: pop_undo must actually restore the game position")
        -- ...without dragging a seat-map verdict from before the disconnect
        -- back over the live one.
        assert.is_true(
            State.hot_seat,
            "undo restored a stale hot_seat=false with one human seated -- "
                .. "switch_seat_for_player now early-returns forever and the human never sees the other hand zone"
        )
    end)

    it("restore_snapshot leaves hot_seat alone in both directions", function()
        State.set_hot_seat(false)
        local snap = State.snapshot()
        State.set_hot_seat(true)
        State.restore_snapshot(snap)
        assert.is_true(State.hot_seat, "a snapshot taken with two humans must not re-arm the per-seat layer")

        State.set_hot_seat(true)
        local solo_snap = State.snapshot()
        State.set_hot_seat(false)
        State.restore_snapshot(solo_snap)
        assert.is_false(State.hot_seat, "a solo snapshot must not disarm a live two-human table either")
    end)
end)
