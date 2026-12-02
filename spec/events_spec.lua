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

describe("Events", function()
    require("config")
    require("state")
    require("events")

    before_each(function()
        Events.reset()
        State.init()
    end)

    describe("on / fire", function()
        it("registers and fires a handler", function()
            local called = false
            Events.on("test_event", function()
                called = true
            end)
            Events.fire("test_event")
            assert.is_true(called)
        end)

        it("passes arguments to handler", function()
            local got_a, got_b
            Events.on("test_event", function(a, b)
                got_a = a
                got_b = b
            end)
            Events.fire("test_event", "hello", 42)
            assert.are.equal("hello", got_a)
            assert.are.equal(42, got_b)
        end)

        it("fires multiple handlers for same event", function()
            local count = 0
            Events.on("test_event", function()
                count = count + 1
            end)
            Events.on("test_event", function()
                count = count + 1
            end)
            Events.fire("test_event")
            assert.are.equal(2, count)
        end)

        it("does not fire handlers for different events", function()
            local called = false
            Events.on("other_event", function()
                called = true
            end)
            Events.fire("test_event")
            assert.is_false(called)
        end)

        it("returns nil when no handlers registered", function()
            local result = Events.fire("nonexistent")
            assert.is_nil(result)
        end)
    end)

    describe("priority ordering", function()
        it("fires priority 1 before priority 2", function()
            local order = {}
            Events.on("test_event", function()
                table.insert(order, "p2")
            end, { priority = 2 })
            Events.on("test_event", function()
                table.insert(order, "p1")
            end, { priority = 1 })
            Events.fire("test_event")
            assert.are.equal("p1", order[1])
            assert.are.equal("p2", order[2])
        end)

        it("fires all four priorities in order", function()
            local order = {}
            Events.on("test_event", function()
                table.insert(order, 4)
            end, { priority = 4 })
            Events.on("test_event", function()
                table.insert(order, 2)
            end, { priority = 2 })
            Events.on("test_event", function()
                table.insert(order, 1)
            end, { priority = 1 })
            Events.on("test_event", function()
                table.insert(order, 3)
            end, { priority = 3 })
            Events.fire("test_event")
            assert.are.same({ 1, 2, 3, 4 }, order)
        end)

        it("defaults to priority 3", function()
            local order = {}
            Events.on("test_event", function()
                table.insert(order, "default")
            end)
            Events.on("test_event", function()
                table.insert(order, "p2")
            end, { priority = 2 })
            Events.on("test_event", function()
                table.insert(order, "p4")
            end, { priority = 4 })
            Events.fire("test_event")
            assert.are.equal("p2", order[1])
            assert.are.equal("default", order[2])
            assert.are.equal("p4", order[3])
        end)
    end)

    -- S66 (G3, game_rules.md section 14.4): the INITIATIVE seat's handlers
    -- fire first within a priority, not the active player's. These two used
    -- to set State.active_player; the comparator no longer reads it.
    describe("initiative ordering within priority", function()
        it("fires the initiative seat's handlers first within same priority", function()
            State.initiative = "player1"
            State.active_player = "player2"
            local order = {}
            Events.on("test_event", function()
                table.insert(order, "p2")
            end, { priority = 3, owner = "player2" })
            Events.on("test_event", function()
                table.insert(order, "p1")
            end, { priority = 3, owner = "player1" })
            Events.fire("test_event")
            assert.are.equal("p1", order[1])
            assert.are.equal("p2", order[2])
        end)

        it("respects the current State.initiative value", function()
            State.initiative = "player2"
            State.active_player = "player1"
            local order = {}
            Events.on("test_event", function()
                table.insert(order, "p1")
            end, { priority = 3, owner = "player1" })
            Events.on("test_event", function()
                table.insert(order, "p2")
            end, { priority = 3, owner = "player2" })
            Events.fire("test_event")
            assert.are.equal("p2", order[1])
            assert.are.equal("p1", order[2])
        end)
    end)

    describe("cancellation", function()
        it("stops propagation when handler returns cancelled", function()
            local second_called = false
            Events.on("test_event", function()
                return { cancelled = true }
            end, { priority = 1 })
            Events.on("test_event", function()
                second_called = true
            end, { priority = 3 })
            Events.fire("test_event")
            assert.is_false(second_called)
        end)

        it("returns cancelled status from fire", function()
            Events.on("test_event", function()
                return { cancelled = true }
            end, { priority = 1 })
            local result = Events.fire("test_event")
            assert.is_not_nil(result)
            assert.is_true(result.cancelled)
        end)

        it("does not cancel if handler returns nil", function()
            local second_called = false
            Events.on("test_event", function()
                return nil
            end, { priority = 1 })
            Events.on("test_event", function()
                second_called = true
            end, { priority = 3 })
            Events.fire("test_event")
            assert.is_true(second_called)
        end)
    end)

    describe("off", function()
        it("removes all handlers for a source_id", function()
            local called = false
            Events.on("test_event", function()
                called = true
            end, { source_id = "card_1" })
            Events.off("card_1")
            Events.fire("test_event")
            assert.is_false(called)
        end)

        it("does not affect handlers from other sources", function()
            local calls = {}
            Events.on("test_event", function()
                table.insert(calls, "card_1")
            end, { source_id = "card_1" })
            Events.on("test_event", function()
                table.insert(calls, "card_2")
            end, { source_id = "card_2" })
            Events.off("card_1")
            Events.fire("test_event")
            assert.are.equal(1, #calls)
            assert.are.equal("card_2", calls[1])
        end)

        it("removes handlers across multiple events", function()
            local called_a, called_b = false, false
            Events.on("event_a", function()
                called_a = true
            end, { source_id = "card_1" })
            Events.on("event_b", function()
                called_b = true
            end, { source_id = "card_1" })
            Events.off("card_1")
            Events.fire("event_a")
            Events.fire("event_b")
            assert.is_false(called_a)
            assert.is_false(called_b)
        end)

        it("handles off for nonexistent source gracefully", function()
            assert.has_no.errors(function()
                Events.off("nonexistent")
            end)
        end)
    end)

    describe("_handlers_by_source", function()
        it("tracks which events a source is registered on", function()
            Events.on("event_a", function() end, { source_id = "card_1" })
            Events.on("event_b", function() end, { source_id = "card_1" })
            local tracked = Events._handlers_by_source["card_1"]
            assert.is_not_nil(tracked)
            assert.is_true(tracked["event_a"])
            assert.is_true(tracked["event_b"])
        end)

        it("cleans up when off is called", function()
            Events.on("test_event", function() end, { source_id = "card_1" })
            Events.off("card_1")
            assert.is_nil(Events._handlers_by_source["card_1"])
        end)

        it("does not track handlers without source_id", function()
            Events.on("test_event", function() end)
            -- No nil-keyed entry should exist
            assert.is_nil(Events._handlers_by_source[nil])
        end)
    end)

    describe("fire_pipeline", function()
        it("returns payload unchanged when no handlers", function()
            local p = { unit_id = "u1", stat_name = "acc", value = 5 }
            local result = Events.fire_pipeline("on_compute_stat", p)
            assert.are.equal(5, result.value)
            assert.are.equal(p, result) -- same table reference
        end)

        it("allows handlers to accumulate value", function()
            Events.on("on_compute_stat", function(payload)
                payload.value = payload.value + 2
            end)
            Events.on("on_compute_stat", function(payload)
                payload.value = payload.value + 3
            end)
            local p = { value = 10 }
            local result = Events.fire_pipeline("on_compute_stat", p)
            assert.are.equal(15, result.value)
        end)

        it("does not short-circuit on cancelled", function()
            local second_called = false
            Events.on("on_compute_stat", function(payload)
                payload.cancelled = true
            end, { priority = 1 })
            Events.on("on_compute_stat", function(payload)
                second_called = true
                payload.value = (payload.value or 0) + 1
            end, { priority = 3 })
            local p = { value = 0 }
            Events.fire_pipeline("on_compute_stat", p)
            assert.is_true(second_called)
            assert.are.equal(1, p.value)
        end)

        it("respects priority ordering", function()
            local order = {}
            Events.on("test_pipe", function()
                table.insert(order, "p3")
            end, { priority = 3 })
            Events.on("test_pipe", function()
                table.insert(order, "p1")
            end, { priority = 1 })
            Events.fire_pipeline("test_pipe", {})
            assert.are.equal("p1", order[1])
            assert.are.equal("p3", order[2])
        end)

        it("respects initiative ordering within priority (S66)", function()
            State.initiative = "player2"
            State.active_player = "player1"
            local order = {}
            Events.on("test_pipe", function()
                table.insert(order, "p1")
            end, { priority = 3, owner = "player1" })
            Events.on("test_pipe", function()
                table.insert(order, "p2")
            end, { priority = 3, owner = "player2" })
            Events.fire_pipeline("test_pipe", {})
            assert.are.equal("p2", order[1])
            assert.are.equal("p1", order[2])
        end)
    end)

    describe("reset", function()
        it("clears all handlers", function()
            Events.on("test_event", function() end)
            Events.reset()
            assert.are.same({}, Events._handlers)
        end)

        it("clears _handlers_by_source", function()
            Events.on("test_event", function() end, { source_id = "card_1" })
            Events.reset()
            assert.are.same({}, Events._handlers_by_source)
        end)
    end)

    describe("snapshot/restore", function()
        it("restore brings back handlers cleared by reset", function()
            local fired = false
            Events.on("e1", function()
                fired = true
            end)
            local snap = Events.snapshot()
            Events.reset()
            Events.fire("e1")
            assert.is_false(fired)
            Events.restore(snap)
            Events.fire("e1")
            assert.is_true(fired)
        end)

        it("restore preserves _handlers_by_source", function()
            Events.on("e1", function() end, { source_id = "src_a" })
            local snap = Events.snapshot()
            Events.reset()
            Events.restore(snap)
            assert.is_not_nil(Events._handlers_by_source["src_a"])
            assert.is_true(Events._handlers_by_source["src_a"]["e1"])
        end)

        it("snapshot is decoupled from later mutations", function()
            Events.on("e1", function() end)
            local snap = Events.snapshot()
            Events.on("e2", function() end)
            Events.restore(snap)
            assert.is_nil(Events._handlers["e2"])
            assert.is_not_nil(Events._handlers["e1"])
        end)

        it("snapshot preserves count of handlers per event", function()
            Events.on("e1", function() end)
            Events.on("e1", function() end)
            local snap = Events.snapshot()
            Events.reset()
            Events.restore(snap)
            assert.are.equal(2, #Events._handlers["e1"])
        end)

        it("mutations to live handlers do not bleed into snapshot list", function()
            Events.on("e1", function() end)
            local snap = Events.snapshot()
            Events.on("e1", function() end)
            Events.restore(snap)
            assert.are.equal(1, #Events._handlers["e1"])
        end)

        it("Events.off after restore still works", function()
            Events.on("e1", function() end, { source_id = "src_b" })
            local snap = Events.snapshot()
            Events.reset()
            Events.restore(snap)
            Events.off("src_b")
            assert.are.equal(0, #(Events._handlers["e1"] or {}))
            assert.is_nil(Events._handlers_by_source["src_b"])
        end)

        it("restore on empty snapshot clears handlers", function()
            local snap = Events.snapshot()
            Events.on("e1", function() end)
            Events.restore(snap)
            assert.are.same({}, Events._handlers)
            assert.are.same({}, Events._handlers_by_source)
        end)
    end)
    -- S24 Stage 5, STEP 0. Events.fire used to table.sort the LIVE handler list
    -- (Events._handlers[event_name]) and then iterate that same table, while
    -- fire_pipeline had always sorted a copy. These pin all three resulting
    -- failures. The re-entrancy one is the load-bearing prerequisite for the
    -- on_move_resolved continuations channel: a continuation resumes on a click,
    -- on a fresh stack, and can re-fire the event while an outer fire is still
    -- iterating.
    describe("fire iterates a stable snapshot (Stage 5 STEP 0)", function()
        before_each(function()
            Events.reset()
        end)

        it("does not run a handler registered DURING the fire in the same pass", function()
            local order = {}
            Events.on("snap_e", function()
                table.insert(order, "cleanup")
            end, { source_id = "s_cleanup", priority = 4 })
            Events.on("snap_e", function()
                -- A replacement-priority handler registered mid-fire. Appended to
                -- the live array, it used to be picked up by this very pass -- at
                -- the TAIL, i.e. after the priority-4 cleanup above.
                Events.on("snap_e", function()
                    table.insert(order, "late_replacement")
                end, { source_id = "s_late", priority = 1 })
                table.insert(order, "trigger")
            end, { source_id = "s_trigger", priority = 3 })

            Events.fire("snap_e")

            assert.are.same({ "trigger", "cleanup" }, order, "the mid-fire registration must not join this pass")

            -- ...but it IS live for the next fire, at its correct priority.
            order = {}
            Events.fire("snap_e")
            assert.are.same({ "late_replacement", "trigger", "cleanup" }, order)
        end)

        -- For a re-entrant fire to actually permute the array, the inner sort
        -- must produce a DIFFERENT order than the outer one -- which needs
        -- handlers with different owners at the same priority AND a change to
        -- State.active_player between the two sorts. (An earlier draft of this
        -- spec used six same-owner handlers; with an all-equal comparator the
        -- sort is a no-op and the spec passed WITH the bug present. Worthless.)
        it("is not permuted by a re-entrant fire that flips the initiative seat", function()
            -- S66: the comparator key is State.initiative now (the spec flips
            -- it directly; the G13 write fence covers lua/, not specs).
            State.initiative = "player1"
            local seen = {}
            local fired_inner = false
            local function mk(label, owner)
                Events.on("perm_e", function()
                    table.insert(seen, label)
                    if label == "a1" and not fired_inner then
                        fired_inner = true
                        -- Flip the comparator key, then re-fire. The inner sort
                        -- ranks player2's handlers first; sorting the LIVE array
                        -- reorders it underneath the outer loop's ipairs cursor.
                        State.initiative = "player2"
                        Events.fire("perm_e")
                    end
                end, { source_id = "s_" .. label, priority = 3, owner = owner })
            end
            mk("a1", "player1")
            mk("a2", "player1")
            mk("b1", "player2")
            mk("b2", "player2")

            Events.fire("perm_e")
            State.initiative = "player1"

            local counts = {}
            for _, v in ipairs(seen) do
                counts[v] = (counts[v] or 0) + 1
            end
            -- Inner pass visits all four, outer pass visits all four: each
            -- handler exactly twice, none skipped, none run three times.
            assert.are.equal(8, #seen, "expected 4 inner + 4 outer, got: " .. table.concat(seen, ","))
            for _, label in ipairs({ "a1", "a2", "b1", "b2" }) do
                assert.are.equal(
                    2,
                    counts[label] or 0,
                    "handler "
                        .. label
                        .. " ran "
                        .. tostring(counts[label] or 0)
                        .. " times, expected 2 -- order: "
                        .. table.concat(seen, ",")
                )
            end
        end)

        it("uses the snapshot taken at fire time even if a handler deregisters mid-pass", function()
            local seen = {}
            Events.on("dereg_e", function()
                table.insert(seen, "first")
                -- Events.off REBINDS Events._handlers[event] to a new filtered
                -- table. The pass in flight keeps its own snapshot, so `second`
                -- still runs -- add and remove now behave the SAME way, which is
                -- the point: one consistent snapshot per pass.
                Events.off("s_second")
            end, { source_id = "s_first", priority = 3 })
            Events.on("dereg_e", function()
                table.insert(seen, "second")
            end, { source_id = "s_second", priority = 3 })

            Events.fire("dereg_e")
            assert.are.same({ "first", "second" }, seen, "the in-flight pass runs its own snapshot")

            seen = {}
            Events.fire("dereg_e")
            assert.are.same({ "first" }, seen, "the next pass sees the deregistration")
        end)
    end)

    -- S24 Stage 5, STEP 1. The generic opt-in continuations channel, lifted out
    -- of combat.lua (:559-577, :534-552, :1082-1100) so on_move_resolved and any
    -- later event can defer a reaction the same way Combat.apply_damage /
    -- Combat.process_defeat already do.
    describe("drain_continuations (Stage 5 STEP 1)", function()
        before_each(function()
            Events.reset()
        end)

        it("calls the terminal exactly once for an empty list", function()
            local calls = 0
            Events.drain_continuations({}, function()
                calls = calls + 1
            end)
            assert.are.equal(1, calls)
        end)

        it("tolerates a nil list and a nil terminal", function()
            assert.has_no.errors(function()
                Events.drain_continuations(nil, nil)
            end)
        end)

        it("runs every continuation in order and then the terminal", function()
            local order = {}
            local list = {
                function(done)
                    table.insert(order, "one")
                    done()
                end,
                function(done)
                    table.insert(order, "two")
                    done()
                end,
            }
            Events.drain_continuations(list, function()
                table.insert(order, "terminal")
            end)
            assert.are.same({ "one", "two", "terminal" }, order)
        end)

        it("waits for an asynchronous continuation before reaching the terminal", function()
            local resume
            local terminal_ran = false
            Events.drain_continuations({
                function(done)
                    resume = done
                end,
            }, function()
                terminal_ran = true
            end)

            assert.is_false(terminal_ran, "the terminal must not run while a continuation is still open")
            resume()
            assert.is_true(terminal_ran)
        end)

        -- Advance-on-failure: a throwing continuation skips its reaction but must
        -- never stall the chain (engine_contracts G1).
        it("advances past a continuation that throws", function()
            local reached = {}
            Events.drain_continuations({
                function()
                    error("boom")
                end,
                function(done)
                    table.insert(reached, "second")
                    done()
                end,
            }, function()
                table.insert(reached, "terminal")
            end)
            assert.are.same({ "second", "terminal" }, reached)
        end)

        it("does not double-run the terminal when a continuation resolves inline", function()
            local calls = 0
            Events.drain_continuations({
                function(done)
                    done()
                end,
            }, function()
                calls = calls + 1
            end)
            assert.are.equal(1, calls)
        end)

        -- THE DOUBLE-TAIL PIN (risk 2, S19-shaped). A continuation that resolves
        -- inline reaches the terminal from INSIDE this drain's own pcall. If the
        -- terminal (the emitter's move tail, which ends in Phases._prompt_action)
        -- throws, pcall swallows it and the drain advances -- re-entering the
        -- terminal. Without the one-shot guard INSIDE drain_continuations the tail
        -- runs twice: double prompt, double handoff, double clear_undo.
        it("runs the terminal only once even when the terminal itself throws", function()
            local calls = 0
            Events.drain_continuations({
                function(done)
                    done()
                end,
            }, function()
                calls = calls + 1
                error("tail blew up")
            end)
            assert.are.equal(1, calls, "a throwing terminal must not be re-entered by the advance-on-failure drain")
        end)

        it("runs the terminal only once when a LATER continuation's tail throws", function()
            local calls = 0
            Events.drain_continuations({
                function(done)
                    done()
                end,
                function(done)
                    done()
                end,
            }, function()
                calls = calls + 1
                error("tail blew up")
            end)
            assert.are.equal(1, calls)
        end)

        -- The list is live, not a snapshot: combat.lua's drains re-read #list on
        -- every step and callers rely on that (a continuation may queue another).
        it("picks up a continuation appended during the drain", function()
            local seen = {}
            local list = {}
            table.insert(list, function(done)
                table.insert(seen, "first")
                table.insert(list, function(d2)
                    table.insert(seen, "late")
                    d2()
                end)
                done()
            end)
            Events.drain_continuations(list, function()
                table.insert(seen, "terminal")
            end)
            assert.are.same({ "first", "late", "terminal" }, seen)
        end)
    end)

    describe("fire_async (Stage 5 STEP 1)", function()
        before_each(function()
            Events.reset()
        end)

        it("seeds a continuations table on the payload", function()
            local seen
            Events.on("async_e", function(payload)
                seen = payload.continuations
            end)
            local payload = { unit_id = "u1" }
            Events.fire_async("async_e", payload, function() end)
            assert.is_table(seen, "handlers must see an opt-in continuations table")
            assert.are.equal(payload.continuations, seen)
        end)

        it("keeps a continuations table the caller already supplied", function()
            local pre = {}
            local payload = { continuations = pre }
            Events.fire_async("async_e", payload, function() end)
            assert.are.equal(pre, payload.continuations)
        end)

        it("drains queued continuations before calling on_complete", function()
            local order = {}
            Events.on("async_e", function(payload)
                table.insert(payload.continuations, function(done)
                    table.insert(order, "deferred")
                    done()
                end)
            end)
            Events.fire_async("async_e", {}, function()
                table.insert(order, "complete")
            end)
            assert.are.same({ "deferred", "complete" }, order)
        end)

        it("holds on_complete until an async continuation resolves", function()
            local resume
            local completed = false
            Events.on("async_e", function(payload)
                table.insert(payload.continuations, function(done)
                    resume = done
                end)
            end)
            Events.fire_async("async_e", {}, function()
                completed = true
            end)
            assert.is_false(completed)
            resume()
            assert.is_true(completed)
        end)

        it("works with no handlers registered", function()
            local completed = false
            Events.fire_async("nobody_listens", {}, function()
                completed = true
            end)
            assert.is_true(completed)
        end)

        it("tolerates a nil payload and a nil on_complete", function()
            assert.has_no.errors(function()
                Events.fire_async("async_e")
            end)
        end)

        -- Cancel semantics (settled decision 2): a {cancelled=true} short-circuit
        -- still drains whatever was queued BEFORE the cancel, and forwards the
        -- cancelled result through to on_complete.
        it("still drains continuations queued before a cancel", function()
            local order = {}
            Events.on("async_e", function(payload)
                table.insert(payload.continuations, function(done)
                    table.insert(order, "queued_before_cancel")
                    done()
                end)
            end, { priority = 1 })
            Events.on("async_e", function()
                return { cancelled = true }
            end, { priority = 2 })
            Events.on("async_e", function(payload)
                table.insert(payload.continuations, function(done)
                    table.insert(order, "after_cancel")
                    done()
                end)
            end, { priority = 3 })

            Events.fire_async("async_e", {}, function()
                table.insert(order, "complete")
            end)
            assert.are.same({ "queued_before_cancel", "complete" }, order)
        end)

        it("forwards the cancelled result to on_complete and to its caller", function()
            Events.on("async_e", function()
                return { cancelled = true }
            end, { priority = 1 })
            local got
            local ret = Events.fire_async("async_e", {}, function(result)
                got = result
            end)
            assert.is_table(got)
            assert.is_true(got.cancelled)
            assert.is_table(ret)
            assert.is_true(ret.cancelled)
        end)

        it("passes nil to on_complete when nothing cancelled", function()
            local called, got = false, "sentinel"
            Events.on("async_e", function() end)
            Events.fire_async("async_e", {}, function(result)
                called = true
                got = result
            end)
            assert.is_true(called)
            assert.is_nil(got)
        end)

        it("runs on_complete once even when it throws", function()
            local calls = 0
            Events.on("async_e", function(payload)
                table.insert(payload.continuations, function(done)
                    done()
                end)
            end)
            Events.fire_async("async_e", {}, function()
                calls = calls + 1
                error("tail blew up")
            end)
            assert.are.equal(1, calls)
        end)
    end)
end)
