-- S33 Stage A — the raiser and the hybrid API.
--
-- Four changes, all of them foundations the eight emitter conversions in
-- Stages B–E stand on:
--
--   A1  `refuse_on_clobber` — an explicit opt-in so a DISPLACED swift_reaction
--       chains back to its raiser instead of stranding it, plus a
--       `note_decision_gave_up(type, "clobbered")` signal for the drops that
--       still chain back to nobody.
--   A2  a nil return from the reactive dispatch means SUSPENDED, not
--       "declined" — without which a resolver that takes ownership and does
--       not finish is re-offered, and charged for, once per depth level.
--   A3  `_open_reaction` is set ABOVE the availability scan, so the scan and
--       the walk that follows it read the same open window.
--   A4  the suppression register — a slot kind the walk cannot yet walk makes
--       its card not live, so it is never offered and never charged.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S33 Stage A", function()
    before_each(function()
        State.init()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        SpellsSwift.reset()
    end)

    -- =========================================================
    -- A1 — refuse_on_clobber
    -- =========================================================
    describe("A1 refuse_on_clobber", function()
        it("fires on_refused when a plain raiser displaces an opted-in entry", function()
            local refused = 0
            State.set_pending_decision({
                type = "swift_reaction",
                refuse_on_clobber = true,
                on_refused = function()
                    refused = refused + 1
                end,
                callback = function() end,
            })
            State.set_pending_decision({ type = "other", callback = function() end })
            assert.are.equal(1, refused)
        end)

        it("fires it AT MOST ONCE even if the same table is displaced again", function()
            local refused = 0
            local entry = {
                type = "swift_reaction",
                refuse_on_clobber = true,
                on_refused = function()
                    refused = refused + 1
                end,
                callback = function() end,
            }
            State.set_pending_decision(entry)
            State.set_pending_decision({ type = "other", callback = function() end })
            -- Re-slot the SAME table and displace it again. The one-shot guard is
            -- `_refused`, and every other refusal site in state.lua checks it.
            State.pending_decision = entry
            State.set_pending_decision({ type = "other2", callback = function() end })
            assert.are.equal(1, refused)
        end)

        it("does NOT fire for a displaced entry that never opted in", function()
            -- The ~61 existing plain raisers, several of which clobber on
            -- purpose (_resume_after_move, the Everkeep yield). The opt-in must
            -- change none of them by construction.
            local refused = 0
            State.set_pending_decision({
                type = "swift_reaction",
                on_refused = function()
                    refused = refused + 1
                end,
                callback = function() end,
            })
            State.set_pending_decision({ type = "other", callback = function() end })
            assert.are.equal(0, refused)
        end)

        it("fires on_refused AFTER the incoming decision has had its render hook", function()
            -- Fix-round-2 ordering (state.lua): whichever call is LAST to touch
            -- State.pending_decision must also be the last to invoke the hook,
            -- or the seat sees one prompt and every click resolves another.
            local order = {}
            State._on_pending_decision = function(d)
                table.insert(order, "render:" .. tostring(d.type))
            end
            State.set_pending_decision({
                type = "swift_reaction",
                refuse_on_clobber = true,
                on_refused = function()
                    table.insert(order, "refused")
                end,
                callback = function() end,
            })
            State.set_pending_decision({ type = "other", callback = function() end })
            assert.are.same({ "render:swift_reaction", "render:other", "refused" }, order)
        end)

        it("does not fire on_refused for an entry that already resolved", function()
            local refused = 0
            local entry = {
                type = "swift_reaction",
                refuse_on_clobber = true,
                on_refused = function()
                    refused = refused + 1
                end,
                callback = function() end,
            }
            State.set_pending_decision(entry)
            State.resolve_decision({})
            -- Put the spent table back in the slot and clobber it.
            State.pending_decision = entry
            State.set_pending_decision({ type = "other", callback = function() end })
            assert.are.equal(0, refused)
        end)

        it("records a give-up when an OPTED-IN decision chains back to nobody", function()
            -- ⚠️ NARROWED BY THE S33 REVIEW ROUND, and the first cut of this test
            -- asserted the wider behaviour: every clobber signalled. Two lenses
            -- refuted that against the field's own contract -- `_decision_gave_up`
            -- means "nothing is on screen", and after a clobber something is --
            -- so the ~61 ordinary raisers stay silent and only the genuine
            -- anomaly signals: an entry that asked to be told and carries no
            -- `on_refused` to tell. The silent-for-ordinary case is pinned in
            -- spec/s33_review_fixes_spec.lua.
            State.set_pending_decision({ type = "lonely", refuse_on_clobber = true, callback = function() end })
            State.set_pending_decision({ type = "other", callback = function() end })
            assert.are.equal("lonely", State._decision_gave_up)
            assert.are.equal("clobbered", State._decision_gave_up_reason)
        end)

        it("does NOT record a give-up when the clobbered decision was told", function()
            -- The signal means "the callback will never run and nobody knows".
            -- An entry whose on_refused ran has been told; a flow that continues
            -- must not raise the give-up flag (phases.lua states the same rule
            -- at both of its own give-up sites).
            State.set_pending_decision({
                type = "swift_reaction",
                refuse_on_clobber = true,
                on_refused = function() end,
                callback = function() end,
            })
            State.set_pending_decision({ type = "other", callback = function() end })
            assert.is_nil(State._decision_gave_up)
        end)

        it("survives an on_refused that throws", function()
            -- set_pending_decision is on the NEVER-THROWS list (G1).
            local ok = pcall(function()
                State.set_pending_decision({
                    type = "swift_reaction",
                    refuse_on_clobber = true,
                    on_refused = function()
                        error("boom")
                    end,
                    callback = function() end,
                })
                State.set_pending_decision({ type = "other", callback = function() end })
            end)
            assert.is_true(ok)
        end)

        it("check_timing_window raises its swift_reaction with refuse_on_clobber set", function()
            -- The one raise this opt-in exists for. Without it a swift_reaction
            -- clobbered by an unrelated raiser strands whichever emitter opened
            -- the window — inherited by all eleven of them.
            local seen = nil
            State._on_pending_decision = function(d)
                seen = d
            end
            State.players.player1.hand = { "Curse of Lethargy" }
            State.players.player1.echo = 10
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }
            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" }, function() end)
            assert.is_table(seen)
            assert.are.equal("swift_reaction", seen.type)
            assert.is_true(seen.refuse_on_clobber)
        end)

        it("a clobbered swift_reaction releases its emitter with responded=false", function()
            local got = nil
            State._on_pending_decision = function(d)
                if d.type == "swift_reaction" then
                    -- An unrelated raiser lands while the window is on screen.
                    State.set_pending_decision({ type = "unrelated", callback = function() end })
                end
            end
            State.players.player1.hand = { "Curse of Lethargy" }
            State.players.player1.echo = 10
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }
            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" }, function(r)
                got = r
            end)
            assert.is_table(got, "the emitter was stranded by the clobber")
            assert.is_false(got.responded)
        end)
    end)

    -- =========================================================
    -- A2 — nil from the reactive dispatch means SUSPENDED
    -- =========================================================
    describe("A2 a suspended reaction is not re-offered", function()
        local PROBE = "S33 Suspending Probe"

        before_each(function()
            CARD_DB[PROBE] = { card_type = "swift", echo_cost = 2, name = PROBE }
            Spells.DEFINITIONS[PROBE] = {
                spell_type = "swift",
                echo_cost = 2,
                effect = "s33_suspend_probe",
                timing = { window = "enemy_activation_start" },
            }
            -- Claims ownership (returns true) and never calls resolver_done —
            -- exactly the shape Arcane Mirroring has when its die callback
            -- throws, minus the throw.
            SpellsSwift._swift_resolvers["s33_suspend_probe"] = function()
                return true
            end
        end)

        after_each(function()
            CARD_DB[PROBE] = nil
            Spells.DEFINITIONS[PROBE] = nil
            SpellsSwift._swift_resolvers["s33_suspend_probe"] = nil
        end)

        it("offers the card exactly once and charges it exactly once", function()
            local offers = 0
            State._decision_auto_resolver = function(decision)
                if decision.type ~= "swift_reaction" then
                    return nil
                end
                offers = offers + 1
                return { card_name = PROBE }
            end
            State.players.player1.hand = { PROBE }
            State.players.player1.echo = 30
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }

            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" })

            assert.are.equal(1, offers)
            assert.are.equal(28, State.players.player1.echo)
        end)

        it("releases its sync caller once, reporting the reaction as played", function()
            State._decision_auto_resolver = function(decision)
                if decision.type ~= "swift_reaction" then
                    return nil
                end
                return { card_name = PROBE }
            end
            State.players.player1.hand = { PROBE }
            State.players.player1.echo = 30
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }

            local result = SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" })

            -- `responded = true` is the honest answer: echo HAS been spent and
            -- the reaction is underway. What this stops is billing the seat for
            -- a suspension by calling it a decline and asking again.
            assert.is_table(result)
            assert.is_true(result.responded)
        end)

        it("does not re-offer on the async arm either, where the caller stays suspended", function()
            -- ⚠️ THIS PINS A DOCUMENTED LIMIT, NOT A FIX. On the async arm a
            -- resolver that takes ownership and never calls `resolver_done`
            -- strands the emitter — that is the pre-existing freeze recorded at
            -- `_swift_resolvers["arcane_mirroring"]`, and A2 does not repair it
            -- (nothing at this layer can: the resolver owns the terminal).
            --
            -- What A2 guarantees on BOTH arms is the part that was strictly
            -- worse than the freeze: the seat is charged exactly once. Written
            -- as an explicit pin so that a future change which "fixes" the
            -- freeze by re-entering the window has to come past this test.
            local offers = 0
            local released = 0
            State._decision_auto_resolver = function(decision)
                if decision.type ~= "swift_reaction" then
                    return nil
                end
                offers = offers + 1
                return { card_name = PROBE }
            end
            State.players.player1.hand = { PROBE }
            State.players.player1.echo = 30
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }

            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" }, function()
                released = released + 1
            end)

            assert.are.equal(1, offers)
            assert.are.equal(28, State.players.player1.echo)
            assert.are.equal(0, released, "the async freeze is inherited; a release here means it moved")
        end)
    end)

    -- =========================================================
    -- A3 — the open window is visible to the availability scan
    -- =========================================================
    describe("A3 _open_reaction is set above the availability scan", function()
        it("is readable from a def's own timing filter", function()
            -- The scan runs `def.timing.filter(context)`. Once the walk's own
            -- filters read the open window (Stage F), the scan and the walk have
            -- to be looking at the same thing — the failure `is_reaction_live`
            -- exists to prevent is the two sides disagreeing.
            local seen_during_scan = "not called"
            CARD_DB["S33 Scan Probe"] = { card_type = "swift", echo_cost = 1, name = "S33 Scan Probe" }
            Spells.DEFINITIONS["S33 Scan Probe"] = {
                spell_type = "swift",
                echo_cost = 1,
                effect = "curse_of_lethargy",
                timing = {
                    window = "enemy_activation_start",
                    filter = function()
                        seen_during_scan = SpellsSwift.open_reaction()
                        return true
                    end,
                },
            }
            State.players.player1.hand = { "S33 Scan Probe" }
            State.players.player1.echo = 10
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }
            State._decision_auto_resolver = function()
                return nil
            end

            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" })

            CARD_DB["S33 Scan Probe"] = nil
            Spells.DEFINITIONS["S33 Scan Probe"] = nil

            assert.is_table(seen_during_scan, "the scan could not see its own window")
            assert.are.equal("enemy_activation_start", seen_during_scan.window)
            assert.are.equal("player1", seen_during_scan.responder)
        end)

        it("restores the previous value when the window offers nothing", function()
            State.players.player1.hand = {}
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }
            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" }, function() end)
            assert.is_nil(SpellsSwift.open_reaction())
        end)

        it("restores the previous value when the seat has reaction prompts off", function()
            State.players.player1.hand = { "Curse of Lethargy" }
            State.players.player1.echo = 10
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }
            State.players.player1.swift_prompts = false
            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" }, function() end)
            assert.is_nil(SpellsSwift.open_reaction())
        end)
    end)

    -- =========================================================
    -- A4 — the suppression register
    -- =========================================================
    describe("A4 the built-slot-kind register", function()
        it("names the kinds the walk can actually walk, in one place", function()
            assert.is_table(SpellsSwift.BUILT_SLOT_KINDS)
            assert.is_true(SpellsSwift.BUILT_SLOT_KINDS.unit)
            assert.is_true(SpellsSwift.BUILT_SLOT_KINDS.mode)
            assert.is_true(SpellsSwift.BUILT_SLOT_KINDS.item)
            assert.is_true(SpellsSwift.BUILT_SLOT_KINDS.card_name)
        end)

        it("makes a card carrying an unbuilt slot kind not live", function()
            -- The example kind was "position" until S34 Stage H built it; a
            -- synthetic never-built sentinel keeps this pin about the REGISTER
            -- rather than about whichever kind happens to be unbuilt today.
            Spells.DEFINITIONS["S33 Unbuilt"] = {
                spell_type = "swift",
                echo_cost = 1,
                effect = "curse_of_lethargy",
                timing = { window = "enemy_activation_start" },
                target_slots = { { kind = "s33_never_built", prompt = "where?" } },
            }
            local live = SpellsSwift.is_reaction_live("S33 Unbuilt", "enemy_activation_start", {}, "player1")
            Spells.DEFINITIONS["S33 Unbuilt"] = nil
            assert.is_false(live)
        end)

        it("leaves a card whose every slot kind IS built alone", function()
            Spells.DEFINITIONS["S33 Built"] = {
                spell_type = "swift",
                echo_cost = 1,
                effect = "curse_of_lethargy",
                timing = { window = "enemy_activation_start" },
                target_slots = { { kind = "mode", prompt = "which?", options = { "a", "b" } } },
            }
            local live = SpellsSwift.is_reaction_live("S33 Built", "enemy_activation_start", {}, "player1")
            Spells.DEFINITIONS["S33 Built"] = nil
            assert.is_true(live)
        end)

        it("suppresses the card at the availability scan, spending no echo", function()
            CARD_DB["S33 Unbuilt Card"] = { card_type = "swift", echo_cost = 2, name = "S33 Unbuilt Card" }
            Spells.DEFINITIONS["S33 Unbuilt Card"] = {
                spell_type = "swift",
                echo_cost = 2,
                effect = "curse_of_lethargy",
                timing = { window = "enemy_activation_start" },
                -- "position" until S34 built it; see the sentinel note above.
                target_slots = { { kind = "s33_never_built", prompt = "where?" } },
            }
            local offered = false
            State._on_pending_decision = function(d)
                if d.type == "swift_reaction" then
                    offered = true
                end
            end
            State.players.player1.hand = { "S33 Unbuilt Card" }
            State.players.player1.echo = 10
            State.units.u1 = { unit_id = "u1", owner = "player2", card_name = "X", health = 5, position = {} }

            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = "u1" }, function() end)

            CARD_DB["S33 Unbuilt Card"] = nil
            Spells.DEFINITIONS["S33 Unbuilt Card"] = nil

            assert.is_false(offered, "a card whose slot kind the walk cannot walk was offered anyway")
            assert.are.equal(10, State.players.player1.echo)
        end)
    end)
end)
