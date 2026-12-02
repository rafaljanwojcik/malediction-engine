-- S34 Stage H -- the anchored `position` slot kind, at walk level.
--
-- WHAT IS UNDER TEST. `Phases._walk_target_slots` gains a sixth slot kind,
-- `position`: the answer is a board point `{x, y, z}`, and the player supplies
-- it by DRAGGING THE STANDEE of the unit an EARLIER slot named (default the
-- previous slot; `on_slot` overrides, the item branch's convention). The walk
-- half raises `action_select_spell_slot_position`, arms
-- `Phases._action_mode = "spell_pick_position"` plus
-- `Phases._pending_position_spell = { unit_id = anchor }` for main.lua's drop
-- door, validates the drop through the slot's own `position_filter`, and
-- clears the pair on EVERY exit.
--
-- HOW EVERY TEST DRIVES IT. `Phases._walk_target_slots` directly, with a
-- synthetic def, the way spec/s33_stage_f_spec.lua drives the trigger-context
-- thread -- because the WALK branch is the thing under test, not any shipped
-- card's def and not the UI renderer. main.lua's drop door and ui.lua's
-- renderer belong to other builders; every answer here arrives through
-- `State.resolve_decision`, which is the same seam the drop door resolves
-- through. No render assertions.
--
-- WHY THE MODE PAIR IS ASSERTED AT PROMPT TIME. The drop door reads
-- `Phases._pending_position_spell.unit_id` to tell this slot's drag from a
-- stray one, and the prompt is on screen the moment set_pending_decision
-- returns -- so a walk that armed the pair only in its callback would leave a
-- window where the drag the prompt just asked for snaps back as a stray.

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

describe("S34 position target slot", function()
    ---Every printToAll message, in order.
    local said
    ---Which walk terminal ran, in order: "targets" / "cancel" / "refused".
    local log
    ---The answers array on_targets received, or nil while none has.
    local got_answers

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

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        said = {}
        log = {}
        got_answers = nil
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry. What is under test is the walk's
        -- answer composition, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---@param opts? table
    ---@return string uid
    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---The walk's three terminals, logged so every test can assert WHICH ran.
    ---@param extra? table merged over the defaults (e.g. trigger_context)
    ---@return table
    local function walk_opts(extra)
        local opts = {
            on_targets = function(t)
                got_answers = t
                table.insert(log, "targets")
            end,
            on_cancel = function()
                table.insert(log, "cancel")
            end,
            on_refused = function()
                table.insert(log, "refused")
            end,
        }
        for k, v in pairs(extra or {}) do
            opts[k] = v
        end
        return opts
    end

    ---Answer the decision currently on screen, the way a seat click (or the
    ---drop door's UI_Decision.resolve) would.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Assert what is on screen. The is_not_nil half matters: on the pre-Stage-H
    ---code the walk ABORTS at the unsupported kind, so a bare `.type` read
    ---would report a nil index instead of naming the slot that never opened.
    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---A two-slot def: a unit slot naming the anchor, then the position slot.
    ---@param pos_slot? table extra fields for the position slot
    ---@return table def
    local function anchored_def(pos_slot)
        pos_slot = pos_slot or {}
        pos_slot.kind = "position"
        pos_slot.prompt = pos_slot.prompt or "Probe -- drag the ally to the destination"
        return {
            target_slots = {
                { kind = "unit", filter = "allies", prompt = "Probe -- choose an ally" },
                pos_slot,
            },
        }
    end

    ---Drive the standard two-slot def up to the position prompt.
    ---@param pos_slot? table
    ---@param extra_opts? table
    local function walk_to_position_prompt(pos_slot, extra_opts)
        make_unit({ unit_id = "a1", owner = "player1", guid = "guid_a1", position = { 2, 1, 3 } })
        Phases._walk_target_slots("player1", "Probe", anchored_def(pos_slot), walk_opts(extra_opts))
        assert_pending("action_select_spell_target", "fixture: the walk must reach the unit slot first")
        answer({ target_id = "a1" })
    end

    -- ============================================================
    -- 1. Raising. The decision type, the context contract, the seat, and
    --    the mode pair main.lua's drop door will read -- all pinned at
    --    prompt time, because that is when the drag can already happen.
    -- ============================================================

    describe("raising", function()
        it("raises action_select_spell_slot_position with the previous slot's answer as anchor", function()
            walk_to_position_prompt()

            assert.is_false(
                said_anything_about("Unsupported target slot kind"),
                "position must be an IMPLEMENTED kind, not one that falls off the end of the walk"
            )
            assert_pending("action_select_spell_slot_position", "a position slot must raise its own decision type")
            local d = State.pending_decision
            assert.are.equal("player1", d.player_key, "the caster's seat answers -- a drag is physical")
            assert.are.equal("Probe", d.context.card_name, "context.card_name stays the SPELL's CARD_DB key")
            assert.are.equal("Probe -- drag the ally to the destination", d.context.prompt)
            assert.are.equal("a1", d.context.unit_id, "the anchor defaults to the PREVIOUS slot's unit")
            assert.is_nil(d.context.mandatory, "an ordinary slot carries no mandatory flag")
        end)

        -- S99 F4 (seen live): Answer the Call's spot prompt read "drag Sigrith
        -- Andravos to the destination" -- the ALLY, while the thing that
        -- arrives is the unit from the hand. A slot may say what its drag
        -- marks (`drag_goal`); the renderer uses it in place of the default.
        it("carries the slot's drag_goal into the context (S99 F4)", function()
            walk_to_position_prompt({ drag_goal = "to where the new unit arrives" })

            assert.are.equal("to where the new unit arrives", State.pending_decision.context.drag_goal)
        end)

        it("an ordinary slot has no drag_goal (S99 F4)", function()
            walk_to_position_prompt()

            assert.is_nil(State.pending_decision.context.drag_goal)
        end)

        it("Answer the Call says what its drag marks, and that the ally goes back (S99 F4)", function()
            local slot = Spells.DEFINITIONS["Answer the Call"].target_slots[3]

            assert.are.equal("position", slot.kind)
            assert.truthy(tostring(slot.drag_goal):find("new unit arrives", 1, true))
            assert.truthy(tostring(slot.drag_goal):find("returns", 1, true))
        end)

        it("arms spell_pick_position mode and the pending holder BEFORE the answer arrives", function()
            walk_to_position_prompt()

            assert.are.equal("spell_pick_position", Phases._action_mode)
            assert.is_table(Phases._pending_position_spell)
            assert.are.equal("a1", Phases._pending_position_spell.unit_id)
        end)

        it("passes mandatory through on the context", function()
            walk_to_position_prompt({ mandatory = true })

            assert_pending("action_select_spell_slot_position")
            assert.is_true(State.pending_decision.context.mandatory)
        end)

        it("on_slot overrides the default previous-slot anchor", function()
            -- Slot 2 is a mode slot, so the DEFAULT anchor (i - 1) would be the
            -- string "go" -- not a unit at all. on_slot = 1 must reach back past
            -- it to the unit slot's answer.
            make_unit({ unit_id = "a1", owner = "player1" })
            local def = {
                target_slots = {
                    { kind = "unit", filter = "allies", prompt = "Probe -- choose an ally" },
                    {
                        kind = "mode",
                        prompt = "Probe -- choose one",
                        options = { { value = "go", label = "Go" } },
                    },
                    { kind = "position", on_slot = 1, prompt = "Probe -- drag it" },
                },
            }
            Phases._walk_target_slots("player1", "Probe", def, walk_opts())
            answer({ target_id = "a1" })
            assert_pending("action_select_spell_slot_mode", "fixture: the mode slot must open second")
            answer({ card_name = "go" })

            assert_pending("action_select_spell_slot_position", "the position slot must still open")
            assert.are.equal("a1", State.pending_decision.context.unit_id, "on_slot must name the anchor")
        end)

        it("defaults the anchor to the PREVIOUS slot with three slots -- not slot 1", function()
            -- S34 fix round [23]: pins `slot.on_slot or (i - 1)`. Every
            -- shipped def anchors on slot 1, where (i - 1) and a hardcoded 1
            -- are indistinguishable -- this fixture's default anchor is
            -- genuinely slot 2, so `or 1` goes red here and nowhere else.
            make_unit({ unit_id = "a1", owner = "player1" })
            make_unit({ unit_id = "a2", owner = "player1" })
            local def = {
                target_slots = {
                    { kind = "unit", filter = "allies", prompt = "Probe -- the first ally" },
                    { kind = "unit", filter = "allies", prompt = "Probe -- the second ally" },
                    { kind = "position", prompt = "Probe -- drag it" },
                },
            }
            Phases._walk_target_slots("player1", "Probe", def, walk_opts())
            answer({ target_id = "a1" })
            assert_pending("action_select_spell_target", "fixture: the second unit slot must open")
            answer({ target_id = "a2" })

            assert_pending("action_select_spell_slot_position")
            assert.are.equal("a2", State.pending_decision.context.unit_id, "the default anchor is the PREVIOUS slot")
            assert.are.equal("a2", Phases._pending_position_spell.unit_id)
        end)
    end)

    -- ============================================================
    -- 2. The destination answer. Positional honesty: the accepted table
    --    lands at the slot's own index in the flat answers array, and the
    --    mode pair is cleared on the way out.
    -- ============================================================

    describe("the destination answer", function()
        it("accepts { destination } into the answers at the slot's own index", function()
            local dest = { 4, 1, 6 }
            walk_to_position_prompt()

            answer({ destination = dest })

            assert.are.same({ "targets" }, log, "the walk must finish, not cancel")
            assert.are.equal(2, #got_answers, "two slots, two answers")
            assert.are.equal("a1", got_answers[1])
            assert.are.equal(dest, got_answers[2], "the destination TABLE itself is the slot's answer")
        end)

        it("clears the mode and the pending holder on accept", function()
            walk_to_position_prompt()

            answer({ destination = { 4, 1, 6 } })

            assert.is_nil(Phases._action_mode, "a leaked mode makes the NEXT standee drop resolve a ghost")
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("snaps the anchor standee HOME at accept -- the drag is an ANSWER, not a move", function()
            -- S34 fix round [2]. Once accept runs, nothing owns the dragged
            -- standee: a counter-spell or an anchored Spell-Immunity ignore
            -- skips the resolver AFTER the answer, and the standee would be
            -- stranded at the destination while unit.position never changed.
            -- So the walk returns the standee to the LOGICAL position at the
            -- moment of accept -- only resolvers move units.
            --
            -- 🔴 AND THE SNAP MUST BE INSTANT (setPosition), NOT SMOOTH.
            -- Measured live (S34): TTS silently refuses a setPositionSmooth
            -- on an object that is already smooth-moving, so a smooth snap
            -- still in flight swallowed the RESOLVER's own smooth move and
            -- the dragged Mauler ended HOME while logically at the
            -- destination. The mock cannot model the in-flight refusal, so
            -- this pins the call SHAPE the live contract requires: the
            -- accept-path snap goes through setPosition; the terminal snaps
            -- (decline/refusal/throw, asserted elsewhere) stay smooth.
            local snapped, smoothed = {}, {}
            local standee = _tts_mock.make_object({ guid = "guid_a1" })
            standee.setPosition = function(pos)
                table.insert(snapped, pos)
            end
            standee.setPositionSmooth = function(pos)
                table.insert(smoothed, pos)
            end
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_a1" then
                    return standee
                end
                return nil
            end
            walk_to_position_prompt()

            answer({ destination = { 4, 1, 6 } })

            assert.are.same({ "targets" }, log, "the accept must still finish the walk")
            assert.are.equal(1, #snapped, "exactly one snap-home, at accept, INSTANT (setPosition)")
            assert.are.equal(State.units.a1.position, snapped[1], "to the unit's LOGICAL position")
            assert.are.equal(0, #smoothed, "no smooth move from the walk at accept -- it would swallow the resolver's")
        end)
    end)

    -- ============================================================
    -- 2b. A prior action mode survives the pick (S34 fix round [10]).
    --     The position branch used to overwrite Phases._action_mode and
    --     clear it to nil on every exit, silently dropping an armed
    --     Shift/Charge toggle -- uniquely among spell casts.
    -- ============================================================

    describe("a prior action mode", function()
        it("an armed shift toggle survives a cancel instead of being nilled", function()
            Phases._action_mode = "shift"
            walk_to_position_prompt()
            assert.are.equal("spell_pick_position", Phases._action_mode, "fixture: the pick armed its own mode")

            answer("cancel")

            assert.are.same({ "cancel" }, log)
            assert.are.equal("shift", Phases._action_mode, "the toggle the player armed must survive the pick")
        end)

        it("survives accept too, and a refusal re-raise re-captures the SAME prior", function()
            Phases._action_mode = "shift"
            local calls = 0
            walk_to_position_prompt({
                position_filter = function()
                    calls = calls + 1
                    return calls > 1
                end,
            })

            answer({ destination = { 40, 1, 40 } })
            assert_pending("action_select_spell_slot_position", "fixture: the first drop is refused and re-raised")
            answer({ destination = { 3, 1, 3 } })

            assert.are.same({ "targets" }, log)
            assert.are.equal("shift", Phases._action_mode, "the restore must survive the re-raise cycle")
        end)
    end)

    -- ============================================================
    -- 3. A missing anchor. The earlier slot's answer may not be a unit at
    --    all (a mode string, a skipped optional slot) -- an optional
    --    position slot skips, a required one aborts by name.
    -- ============================================================

    describe("a missing anchor", function()
        ---A def whose position slot anchors on a MODE answer -- a string that
        ---is not a unit id, so the anchor lookup finds nothing.
        ---@param pos_extra? table
        ---@return table def
        local function ghost_anchor_def(pos_extra)
            local pos_slot = { kind = "position", prompt = "Probe -- drag it" }
            for k, v in pairs(pos_extra or {}) do
                pos_slot[k] = v
            end
            return {
                target_slots = {
                    {
                        kind = "mode",
                        prompt = "Probe -- choose one",
                        options = { { value = "ghost", label = "Ghost" } },
                    },
                    pos_slot,
                },
            }
        end

        it("SKIPS an optional position slot, contributing nothing", function()
            Phases._walk_target_slots("player1", "Probe", ghost_anchor_def({ optional = true }), walk_opts())
            assert_pending("action_select_spell_slot_mode")
            answer({ card_name = "ghost" })

            assert.are.same({ "targets" }, log, "an empty OPTIONAL slot must be skipped, not aborted")
            assert.are.equal(1, #got_answers, "the skipped slot contributes nothing")
            assert.are.equal("ghost", got_answers[1])
            assert.is_false(said_anything_about("No unit to drag"))
        end)

        it("aborts a required position slot with 'No unit to drag'", function()
            Phases._walk_target_slots("player1", "Probe", ghost_anchor_def(), walk_opts())
            assert_pending("action_select_spell_slot_mode")
            answer({ card_name = "ghost" })

            assert.is_true(
                said_anything_about("No unit to drag for Probe"),
                "the abort must name the missing anchor; saw: " .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log, "the walk's on_cancel teardown must run")
            assert.is_nil(Phases._action_mode, "the mode is armed only AFTER the anchor check")
            assert.is_nil(Phases._pending_position_spell)
        end)
    end)

    -- ============================================================
    -- 4. answered_by = "opponent" is refused loudly, the unit branch's
    --    reasoning: a drag is physical and the anchor geometry belongs to
    --    the seat that named it. Silence would invert an authored rule.
    -- ============================================================

    describe("answered_by = opponent", function()
        it("aborts loudly instead of routing the drag to another seat", function()
            make_unit({ unit_id = "a1", owner = "player1" })
            Phases._walk_target_slots("player1", "Probe", anchored_def({ answered_by = "opponent" }), walk_opts())
            assert_pending("action_select_spell_target")
            answer({ target_id = "a1" })

            assert.is_true(
                said_anything_about("is a position slot and cannot be answered by another seat"),
                "an unsupported FIELD on a supported kind deserves the same noise as an unsupported kind; saw: "
                    .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log)
            assert.is_nil(State.pending_decision, "no position prompt may be raised at either seat")
        end)
    end)

    -- ============================================================
    -- 5. Cancel. abort(nil): on_cancel fires, nothing is printed, nothing
    --    is accepted, the mode pair is cleared, and the anchor standee is
    --    snapped back to its logical position (the player may have nudged
    --    it before declining).
    -- ============================================================

    describe("a cancel answer", function()
        it("aborts silently and clears the mode pair", function()
            walk_to_position_prompt()

            answer("cancel")

            assert.are.same({ "cancel" }, log, "on_cancel must fire, and neither of the other terminals")
            assert.are.equal(0, #said, "a cancellation is not an engine failure -- nothing is printed")
            assert.is_nil(got_answers, "nothing may be accepted")
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("snaps the anchor standee back to its logical position", function()
            local snapped = {}
            local standee = _tts_mock.make_object({ guid = "guid_a1" })
            standee.setPositionSmooth = function(pos)
                table.insert(snapped, pos)
            end
            -- _tts_mock snapshots _G.getObjectFromGUID, so this cannot leak.
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_a1" then
                    return standee
                end
                return nil
            end
            walk_to_position_prompt()

            answer("cancel")

            assert.are.equal(1, #snapped, "the anchor standee must be snapped back exactly once")
            assert.are.equal(State.units.a1.position, snapped[1], "to the unit's LOGICAL position")
        end)
    end)

    -- ============================================================
    -- 6. position_filter. A refused destination RE-RAISES the same slot
    --    (a bad drop re-prompts instead of casting-then-silently-failing);
    --    a THROW is not a rules refusal and aborts with its own message.
    -- ============================================================

    describe("position_filter", function()
        it("re-raises the same slot on (false, reason), then accepts a legal drop", function()
            local calls = 0
            walk_to_position_prompt({
                position_filter = function()
                    calls = calls + 1
                    if calls == 1 then
                        return false, "too far for Probe"
                    end
                    return true
                end,
            })

            answer({ destination = { 40, 1, 40 } })

            assert.is_true(
                said_anything_about("too far for Probe"),
                "the refusal reason must be printed; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_slot_position", "the SAME slot must be re-raised")
            assert.are.same({}, log, "nothing was accepted and no terminal ran")
            assert.are.equal("spell_pick_position", Phases._action_mode, "the re-raise must re-arm the mode")

            local dest = { 3, 1, 3 }
            answer({ destination = dest })

            assert.are.same({ "targets" }, log)
            assert.are.equal(2, #got_answers, "the refused first try must not have leaked into the answers")
            assert.are.equal(dest, got_answers[2])
        end)

        it("prints a default reason when the filter supplies none", function()
            walk_to_position_prompt({
                position_filter = function()
                    return false
                end,
            })

            answer({ destination = { 40, 1, 40 } })

            assert.is_true(
                said_anything_about("Probe: that destination is not legal"),
                "a bare false still owes the seat a line; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_slot_position")
        end)

        it("snaps the standee back on a refused destination", function()
            local snapped = {}
            local standee = _tts_mock.make_object({ guid = "guid_a1" })
            standee.setPositionSmooth = function(pos)
                table.insert(snapped, pos)
            end
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_a1" then
                    return standee
                end
                return nil
            end
            walk_to_position_prompt({
                position_filter = function()
                    return false, "no"
                end,
            })

            answer({ destination = { 40, 1, 40 } })

            assert.are.equal(1, #snapped, "the refused drop must not leave the standee at an illegal spot")
            assert.are.equal(State.units.a1.position, snapped[1])
        end)

        it("a THROWING filter aborts -- a throw is not a rules refusal -- and still snaps the standee back", function()
            -- S34 fix round [5]: the throw arm was the only non-accept exit
            -- of the callback that skipped snap_anchor_back(), leaving the
            -- standee at the unvalidated drop point while the cast unwound.
            local snapped = {}
            local standee = _tts_mock.make_object({ guid = "guid_a1" })
            standee.setPositionSmooth = function(pos)
                table.insert(snapped, pos)
            end
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_a1" then
                    return standee
                end
                return nil
            end
            walk_to_position_prompt({
                position_filter = function()
                    error("author typo")
                end,
            })

            answer({ destination = { 4, 1, 6 } })

            assert.is_true(
                said_anything_about("Could not validate the destination for Probe"),
                "a fault must be named as one, not re-prompted forever; saw: " .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log)
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
            assert.are.equal(1, #snapped, "the unvalidated drop point must not keep the standee")
            assert.are.equal(State.units.a1.position, snapped[1])
        end)

        it("is called as (dest, answers, per_slot, pk, trigger_context)", function()
            local seen
            local dest = { 4, 1, 6 }
            make_unit({ unit_id = "a1", owner = "player1" })
            Phases._walk_target_slots(
                "player1",
                "Probe",
                anchored_def({
                    position_filter = function(...)
                        seen = { ... }
                        return true
                    end,
                }),
                walk_opts({ trigger_context = { marker = "S34" } })
            )
            answer({ target_id = "a1" })
            answer({ destination = dest })

            assert.is_table(seen, "the filter never ran")
            assert.are.equal(dest, seen[1], "dest first")
            assert.are.equal("a1", seen[2][1], "then the flat answers so far")
            assert.are.equal("a1", seen[3][1][1], "then per_slot")
            assert.are.equal("player1", seen[4], "then the casting seat")
            assert.are.equal("S34", seen[5].marker, "then the trigger context, F-thread convention")
            assert.are.same({ "targets" }, log, "a true return accepts")
        end)
    end)

    -- ============================================================
    -- 6b. The rejection re-raises are BOUNDED (S34 fix round [0]).
    --     Both rejection channels -- a refused destination and a compelled
    --     decline -- ride the same _bounded_reraise streak the unit and
    --     list kinds use, so a scripted answerer that never converges (a
    --     harness scenario, a replay, the Stage 3 bot) exits through the
    --     walk's OWN terminal with the mode pair cleared -- never through
    --     state.lua's depth-cap give-up with the pair leaked armed.
    -- ============================================================

    describe("bounded rejection re-raises", function()
        it("a scripted answerer that never passes the filter exits through the walk terminal", function()
            local raises = 0
            State._decision_auto_resolver = function(d)
                if d.type == "action_select_spell_target" then
                    return { target_id = "a1" }
                end
                if d.type == "action_select_spell_slot_position" then
                    raises = raises + 1
                    return { destination = { 40, 1, 40 } }
                end
                return nil
            end
            make_unit({ unit_id = "a1", owner = "player1", guid = "guid_a1", position = { 2, 1, 3 } })

            Phases._walk_target_slots(
                "player1",
                "Probe",
                anchored_def({
                    position_filter = function()
                        return false, "never legal"
                    end,
                }),
                walk_opts()
            )

            assert.are.same({ "cancel" }, log, "the walk's OWN terminal must run -- not the engine-health give-up")
            assert.are.equal(4, raises, "the initial raise plus the cap of 3 re-raises, then stop asking")
            assert.is_nil(State.pending_decision)
            assert.is_nil(Phases._action_mode, "the mode pair must not leak on the exhaustion path")
            assert.is_nil(Phases._pending_position_spell)
            assert.is_nil(State._decision_gave_up, "a flow that continues must not raise the give-up signal")
        end)

        it("a scripted answerer that always declines a COMPELLED slot exits the same way", function()
            local raises = 0
            State._decision_auto_resolver = function(d)
                if d.type == "action_select_spell_target" then
                    return { target_id = "a1" }
                end
                if d.type == "action_select_spell_slot_position" then
                    raises = raises + 1
                    return "cancel"
                end
                return nil
            end
            make_unit({ unit_id = "a1", owner = "player1", guid = "guid_a1", position = { 2, 1, 3 } })

            Phases._walk_target_slots("player1", "Probe", anchored_def({ mandatory = true }), walk_opts())

            assert.are.same({ "cancel" }, log, "the compelled channel shares the SAME cap and terminal")
            assert.are.equal(4, raises)
            assert.is_nil(State.pending_decision)
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
            assert.is_nil(State._decision_gave_up)
        end)
    end)

    -- ============================================================
    -- 7. mandatory: a decline ANSWER re-raises the slot instead of
    --    aborting the walk -- fence-level parity with the other kinds; no
    --    shipped def sets it.
    -- ============================================================

    describe("a mandatory position slot", function()
        it("re-raises on a decline instead of aborting", function()
            walk_to_position_prompt({ mandatory = true })

            answer("cancel")

            assert_pending("action_select_spell_slot_position", "a compelled slot may not be declined away")
            assert.are.same({}, log, "no terminal may run on the decline")
            assert.are.equal("spell_pick_position", Phases._action_mode, "the re-raise must re-arm the mode")

            answer({ destination = { 3, 1, 3 } })
            assert.are.same({ "targets" }, log, "the re-raised slot must still accept")
        end)
    end)

    -- ============================================================
    -- 8. The refusal wire. A refused RENDER is not a cancellation: it must
    --    reach abort_refused (the caller's on_refused), with the mode pair
    --    cleared -- otherwise the next standee drop resolves a ghost.
    -- ============================================================

    describe("the refusal wire", function()
        it("delivers the caller's on_refused and clears the mode pair", function()
            -- Fail the render of exactly this decision type, the way the
            -- CLR/NRE class does in TTS: State.set_pending_decision pcalls
            -- this hook, and a throw clears the slot and fires the decision's
            -- own on_refused.
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_position" then
                    error("simulated render fault")
                end
            end
            make_unit({ unit_id = "a1", owner = "player1" })
            Phases._walk_target_slots("player1", "Probe", anchored_def(), walk_opts())
            assert_pending("action_select_spell_target", "fixture: the unit slot renders fine")

            answer({ target_id = "a1" })

            assert.are.same({ "refused" }, log, "a refused render is not a cancellation and is not a cast")
            assert.is_nil(Phases._action_mode, "the pair was armed before the raise, so the refusal must clear it")
            assert.is_nil(Phases._pending_position_spell)
        end)
    end)

    -- ============================================================
    -- 9. Liveness. The anchor is named by an EARLIER slot and the probe
    --    runs slot-one-only with no answers, so agreement with the walk is
    --    uncomputable: the documented fall-open.
    --
    --    ⚠️ THIS TEST CANNOT FAIL FIRST. An unrecognised kind already falls
    --    open to true at the bottom of _slot_has_candidates, so the explicit
    --    arm is behaviourally identical to its own absence. It is pinned
    --    anyway so that a future arm that tries to COMPUTE an answer for a
    --    position slot (and gets it wrong in the withholding direction --
    --    the expensive direction) has one test to argue with.
    -- ============================================================

    describe("liveness", function()
        it("_slot_has_candidates answers true for a position slot", function()
            assert.is_true(Phases._slot_has_candidates("player1", {}, { kind = "position", prompt = "drag" }))
        end)
    end)

    -- ============================================================
    -- 10. The SKILL twin (S34 fix round [21]). Found by the twin
    --     comparison: _prompt_skill_position armed its mode pair before
    --     the raise but supplied no on_refused, so a refused render leaked
    --     skill_pick_position + _pending_position_skill and the bearer's
    --     next standee drop resolved a ghost -- the exact leak the spell
    --     branch's on_refused exists to prevent.
    -- ============================================================

    describe("the skill-position twin's refusal wire", function()
        it("a refused render clears the skill pair and re-prompts the action", function()
            local prompted = 0
            Phases._prompt_action = function()
                prompted = prompted + 1
            end
            State._on_pending_decision = function(d)
                if d.type == "action_select_skill_position" then
                    error("simulated render fault")
                end
            end
            local uid = make_unit({ unit_id = "sk1", owner = "player1" })

            Phases._prompt_skill_position(uid, "Teleport", {})

            assert.is_nil(Phases._action_mode, "the pair was armed before the raise; the refusal must clear it")
            assert.is_nil(Phases._pending_position_skill)
            assert.are.equal(1, prompted, "the action menu must come back -- the cancel arm's own teardown")
        end)
    end)
end)
