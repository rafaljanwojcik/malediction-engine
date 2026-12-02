-- S29: the STRANDED spell card.
--
-- THE BUG (confirmed in live play). Dragging a channel/swift out of hand during
-- the action prompt runs main._handle_action_card_drop, which arms
-- Bridge.capture_spell_drop(guid, owner, card_name). That capture has ONE consumer
-- in the whole repo -- Bridge._on_spell_resolved_move_card, the on_spell_resolved
-- listener, which flies the card to the discard pile. So every path where the
-- cast does NOT resolve leaves the physical card lying on the battlefield while
-- Spells.play_spell (which only debits the logical hand inside post_resolved,
-- strictly downstream of on_spell_resolved) still says the player is holding it.
-- Physical and logical diverge, and nothing in the engine ever points at that
-- card again.
--
-- Every test here drives the REAL seat path -- Phases._action_spell(pk, name,
-- nil) / Phases._action_execute{action="spell"} with the capture armed exactly
-- the way main.lua arms it -- and then answers the pending decision the way a
-- click would. A test that called Spells.play_spell directly would never arm a
-- capture and so could not see this bug at all.
--
-- WHAT IS DELIBERATELY *NOT* TESTED HERE, because returning the card there
-- would be an active bug (see the handoff's must-not-return list):
--   * a COUNTERED spell -- it reports {valid=true, cancelled=true} and still
--     fires on_spell_resolved, so the card is already in the discard where it
--     belongs. The last describe block pins that non-regression.
--   * the three bare `on_cancel()` CALL SITES inside _prompt_spell_target's
--     body -- they are shared with five non-drag callers (legacies:917/3773,
--     spells_swift:982, phases:3375, phases:3795), several of which run as
--     continuations while an OUTER drag's capture is legitimately in flight.
--     The fix lives in the DEFAULT on_cancel closure only. The last describe
--     block pins that too.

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
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("phases")
require("terrain")
require("bridge")
require("ui")

-- Captured at load, BEFORE any before_each stubs it, so one test can drive the
-- shipped placement path end to end.
local REAL_MOVE_CARD_TO_HAND = Bridge.move_card_to_hand

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S29 stranded spell card", function()
    ---Every Bridge.move_card_to_hand dispatch, in order.
    local returned
    ---Every Bridge.move_card_to_discard dispatch, in order.
    local discarded

    ---Build a unit from a REAL CARD_DB entry so the statline nesting matches
    ---production (fixture-shape rule: an invented flat stub hides real bugs).
    local function make_unit(uid, owner, position)
        State.units[uid] = {
            guid = "guid_" .. uid,
            card_name = uid,
            owner = owner,
            position = position or { 0, 1, 0 },
            exhausted = false,
            health = 20,
            max_health = 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
            skills = {},
        }
        return uid
    end

    ---Arm the capture EXACTLY the way main._handle_action_card_drop does.
    ---
    ---🔴 THE NAME IS NOT OPTIONAL, and leaving it out silently voided this
    ---whole file. S30 B1 made `Bridge._on_spell_resolved_move_card` consume
    ---only the resolution whose {player_key, card_name} MATCH the capture --
    ---because four emitters fire on_spell_resolved and one of them is the
    ---OPPONENT's reactive swift, mid-flight of this drag. A capture armed with
    ---two arguments has no name to match on, so every test here landed on the
    ---permissive no-name branch that no production caller can now produce.
    ---MEASURED 2026-08-16: with the two-argument call, breaking the match test
    ---outright (`if true then`, i.e. a named capture is NEVER consumed and the
    ---discard-on-resolve path is fully dead) left this file plus
    ---spec/bridge_spec.lua at 476 successes / 0 failures -- including the
    ---non-regression test below that exists to catch exactly that.
    ---@param card_guid string
    ---@param pk string
    ---@param card_name string name of the spell being dragged; required
    local function drag(card_guid, pk, card_name)
        assert.is_string(card_name, "drag() must carry the card name -- production passes three arguments")
        Bridge.capture_spell_drop(card_guid, pk, card_name)
    end

    ---Answer the decision currently on screen, the way a seat click would.
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---🔴 S31. This file's subject is the PHYSICAL card's journey when a cast is
    ---cancelled, refused or countered -- the capture/release seam and the
    ---`on_spell_resolved` discard listener. Several tests therefore need a spell
    ---that raises NO picker, so the drag goes straight through
    ---`Phases._action_spell` into `Spells.play_spell` where that seam is
    ---observable. They got that by BORROWING it from `Pact of Demise`, which
    ---happened to declare no target shape.
    ---
    ---S31 migrated Pact of Demise and the property vanished under four of them.
    ---Substituting another card only moves the trip-wire: every spell whose
    ---resolver reads a target is eventually migrated, which is the whole point
    ---of Phase 2's closure criterion. So strip the shape explicitly and the
    ---tests stop caring what any later wave does.
    ---@type table<string, table>
    local stripped_defs = {}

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

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Terrain.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        without_target_shape("Pact of Demise")

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = nil, player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}

        returned = {}
        discarded = {}
        -- Bridge is snapshot/restored by _tts_mock, so these cannot leak.
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(returned, { pk = pk, guid = guid })
            return true
        end
        Bridge.move_card_to_discard = function(pk, guid)
            table.insert(discarded, { pk = pk, guid = guid })
            return true
        end
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry. What is under test is the card
        -- return, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end

        make_unit("hero", "player1", { 0, 1, 0 })
        make_unit("ogre", "player2", { 3, 1, 0 })

        State.current_activation = {
            unit_id = "hero",
            player_key = "player1",
            ap = 2,
            actions_taken = {},
        }
    end)

    ---Assert the captured card flew home and the capture is disarmed.
    local function assert_returned_home(guid, pk)
        assert.are.equal(
            1,
            #returned,
            "the dragged card must be returned to its owner's hand exactly once "
                .. "(got "
                .. #returned
                .. " Bridge.move_card_to_hand calls)"
        )
        assert.are.equal(guid, returned[1].guid)
        assert.are.equal(pk, returned[1].pk)
        assert.is_nil(Bridge._pending_spell_drop, "the capture must be disarmed so nothing re-consumes it")
        assert.are.equal(0, #discarded, "a cast that never resolved must NOT send the card to discard")
    end

    -- ============================================================
    -- 1. The target picker's DEFAULT on_cancel -- the one door owned by a
    --    dragged cast. Three sub-paths funnel through it.
    -- ============================================================

    describe("target picker, default on_cancel (phases.lua:3561)", function()
        it("returns the card when the player answers the picker with cancel", function()
            State.players.player1.hand = { "Unmake" }
            drag("card_unmake", "player1", "Unmake")

            Phases._action_spell("player1", "Unmake", nil)
            assert.are.equal("action_select_spell_target", State.pending_decision.type)

            answer("cancel")

            assert_returned_home("card_unmake", "player1")
            -- The LOGICAL hand is not ours to touch -- play_spell was never
            -- entered, so the card must still be listed in hand.
            assert.are.same({ "Unmake" }, State.players.player1.hand)
        end)

        it("returns the card on the 'No valid targets' short-circuit", function()
            -- Writhing Pain filters `enemies`; remove the only enemy so the
            -- picker short-circuits before set_pending_decision.
            State.units.ogre = nil
            State.players.player1.hand = { "Writhing Pain" }
            drag("card_writhing", "player1", "Writhing Pain")

            Phases._action_spell("player1", "Writhing Pain", nil)

            assert_returned_home("card_writhing", "player1")
            assert.are.same({ "Writhing Pain" }, State.players.player1.hand)
        end)

        it("returns the card on the unrecognised-envelope catch-all", function()
            State.players.player1.hand = { "Unmake" }
            drag("card_unmake2", "player1", "Unmake")

            Phases._action_spell("player1", "Unmake", nil)
            assert.are.equal("action_select_spell_target", State.pending_decision.type)

            -- Neither "cancel", nor {targets=...}, nor {target_id=...}.
            answer({ nonsense = true })

            assert_returned_home("card_unmake2", "player1")
        end)

        it("is a no-op when nothing was dragged (Liastrum/Runefold-style replays)", function()
            State.players.player1.hand = { "Unmake" }
            -- No drag() -- nothing armed.

            Phases._action_spell("player1", "Unmake", nil)
            answer("cancel")

            assert.are.equal(0, #returned, "no capture armed => no card may be moved")
            assert.is_nil(Bridge._pending_spell_drop)
        end)
    end)

    -- ============================================================
    -- 2. The slot walk's `abort` -- S29's thirteen exits, one insertion.
    -- ============================================================

    describe("_walk_target_slots abort (phases.lua:3699)", function()
        it("returns the card when slot 1 of a multi-slot spell is cancelled", function()
            State.players.player1.hand = { "Shatter" }
            drag("card_shatter", "player1", "Shatter")

            Phases._action_spell("player1", "Shatter", nil)
            assert.is_not_nil(State.pending_decision, "Shatter must open its slot-1 unit picker")

            answer("cancel")

            assert_returned_home("card_shatter", "player1")
            assert.are.same({ "Shatter" }, State.players.player1.hand)
        end)

        it("returns the card when a mandatory slot has no candidates at all", function()
            -- Shatter's slot 1 filters `enemies`; with none on the board the
            -- walk aborts before any prompt is raised.
            State.units.ogre = nil
            State.players.player1.hand = { "Shatter" }
            drag("card_shatter2", "player1", "Shatter")

            Phases._action_spell("player1", "Shatter", nil)

            assert_returned_home("card_shatter2", "player1")
        end)

        it("returns the card exactly once -- the walk's picker must not double-fire", function()
            State.players.player1.hand = { "Shatter" }
            drag("card_shatter3", "player1", "Shatter")

            Phases._action_spell("player1", "Shatter", nil)
            answer("cancel")

            -- The walk raises _prompt_spell_target with its OWN on_cancel, so
            -- the picker's default closure must NOT also fire. If both ran we
            -- would see two dispatches -- the second against a nil capture,
            -- which is silent today but would mask a real double-move the
            -- moment the helper stopped disarming first.
            assert.are.equal(1, #returned)
        end)
    end)

    -- ============================================================
    -- 3. A cast Spells.can_play_spell refuses. The user's "a channel was
    --    already played this activation" report is the first of the three.
    --
    -- ⚠️ THESE THREE MOVED IN S31 AND STILL PASS, so read the title rather than
    --    the outcome. They were written against _action_spell's `on_spell_done,
    --    result.valid == false` block; S31 added a pre-cast gate at the TOP of
    --    _action_spell (the same Spells.can_play_spell call, moved ahead of the
    --    prompts), so all three are now refused there instead. MEASURED with a
    --    beacon on both branches across the whole suite: 4 pre-check refusals,
    --    of which 3 are these; the on_spell_done branch is reached exactly once
    --    in the entire suite, by spec/s31_closeout_spec.lua's mid-walk test.
    --
    --    What they assert -- the dragged card comes home, the logical hand is
    --    untouched -- is true of BOTH branches, which is why nothing went red.
    --    Keep them: they are the only cover for the pre-check's teardown.
    -- ============================================================

    describe("_action_spell, a cast can_play_spell refuses (S31: the pre-check branch)", function()
        it("returns the card when a second channel is refused this activation", function()
            State.current_activation.channel_played = true
            State.players.player1.hand = { "Pact of Demise" }
            drag("card_pact", "player1", "Pact of Demise")

            Phases._action_spell("player1", "Pact of Demise", nil)

            assert_returned_home("card_pact", "player1")
            assert.are.same(
                { "Pact of Demise" },
                State.players.player1.hand,
                "can_play_spell is pure -- the logical hand must be untouched"
            )
        end)

        it("returns the card when the cast is refused for insufficient echo", function()
            State.players.player1.echo = 0
            State.players.player1.hand = { "Pact of Demise" }
            drag("card_pact2", "player1", "Pact of Demise")

            Phases._action_spell("player1", "Pact of Demise", nil)

            assert_returned_home("card_pact2", "player1")
        end)

        it("returns the card when it is not the owning unit's activation", function()
            -- player2's channel, player1's unit is activating.
            State.players.player2.hand = { "Pact of Demise" }
            State.players.player2.echo = 30
            drag("card_pact3", "player2", "Pact of Demise")

            Phases._action_spell("player2", "Pact of Demise", nil)

            assert_returned_home("card_pact3", "player2")
        end)
    end)

    -- ============================================================
    -- 4. "Unknown spell". main.lua screens the drag against CARD_DB while
    --    _action_spell screens against Spells.DEFINITIONS.
    --
    --    🔴 MEASURED, correcting the discovery brief: those two sets are
    --    currently EQUAL. All 75 channel/swift cards in CARD_DB have a
    --    DEFINITIONS entry, so a seat CANNOT reach this branch by dragging
    --    today. (The S29 header's "41 of 75 cannot deliver their effect" is
    --    about the answer protocol -- resolvers fed the wrong slot shapes --
    --    not about missing definitions.) This branch is therefore hardened
    --    defensively, for the first card that ships a CARD_DB row ahead of
    --    its resolver; the spec has to remove a definition to reach it.
    -- ============================================================

    describe("_action_spell unknown-spell branch (phases.lua:1962)", function()
        it("returns a dragged card whose definition is missing", function()
            local saved = Spells.DEFINITIONS["Unmake"]
            Spells.DEFINITIONS["Unmake"] = nil
            finally(function()
                Spells.DEFINITIONS["Unmake"] = saved
            end)

            State.players.player1.hand = { "Unmake" }
            drag("card_unimpl", "player1", "Unmake")

            Phases._action_spell("player1", "Unmake", nil)

            assert_returned_home("card_unimpl", "player1")
        end)
    end)

    -- ============================================================
    -- 5. The Frenzied charge compulsion -- refused BEFORE _action_spell is
    --    ever entered, so none of the sites above can catch it. It already
    --    snaps the STANDEE back for move/shift and had no card equivalent:
    --    that asymmetry IS the bug.
    -- ============================================================

    describe("Frenzied charge gate in _action_execute (phases.lua:1013)", function()
        before_each(function()
            State.current_activation.frenzied_must_charge = true
            State.current_activation.charged_this_activation = false
            State.current_activation.ap = 2
            Movement.can_charge_any = function()
                return true
            end
        end)

        -- S125 (FAQ July 2026 FRENZIED): "Q: If a unit with Frenzied is able to
        -- charge during its activation, can I play Channels before charging?
        -- A: Yes." -- the compulsion no longer refuses a dragged channel (this
        -- example used to assert the card was returned home); the cast keeps
        -- its capture, as a legal cast does.
        it("a dragged channel under the Frenzied compulsion is CAST, not refused (FAQ)", function()
            assert.is_true(
                Actions.frenzied_charge_required("hero"),
                "fixture guard: the compulsion must actually be active"
            )
            State.players.player1.hand = { "Unmake" }
            drag("card_frenzied", "player1", "Unmake")

            Phases._action_execute({ action = "spell", card_name = "Unmake" })

            assert.are.equal(0, #returned, "a legal cast keeps its capture armed for the discard listener")
            assert.is_not_nil(Bridge._pending_spell_drop, "the capture survives to reach on_spell_resolved")
        end)

        it("does not fire when the compulsion is satisfied (the cast proceeds)", function()
            State.current_activation.charged_this_activation = true
            State.players.player1.hand = { "Unmake" }
            drag("card_ok", "player1", "Unmake")

            Phases._action_execute({ action = "spell", card_name = "Unmake" })

            assert.are.equal(0, #returned, "a legal cast must keep its capture armed for the discard listener")
            assert.is_not_nil(Bridge._pending_spell_drop, "the capture must survive to reach on_spell_resolved")
        end)
    end)

    -- ============================================================
    -- 6. Bridge.release_spell_drop itself -- against a REAL object, not a
    --    stubbed Bridge, so the userdata guard is exercised.
    -- ============================================================

    describe("Bridge.release_spell_drop", function()
        it("is a no-op and reports false when nothing is armed", function()
            Bridge._pending_spell_drop = nil
            assert.is_false(Bridge.release_spell_drop())
            assert.are.equal(0, #returned)
        end)

        it("is idempotent -- a second call moves nothing", function()
            drag("card_idem", "player1", "Unmake")
            assert.is_true(Bridge.release_spell_drop())
            assert.is_false(Bridge.release_spell_drop())
            assert.are.equal(1, #returned)
        end)

        it("disarms even when the physical move fails, so nothing re-consumes a stale GUID", function()
            Bridge.move_card_to_hand = function()
                return false
            end
            drag("card_gone", "player1", "Unmake")

            assert.is_false(Bridge.release_spell_drop())
            assert.is_nil(Bridge._pending_spell_drop)
        end)

        it("survives a CLR-class fault inside the move without throwing", function()
            -- The documented TTS fault class: a stale userdata reference throws
            -- from inside the Bridge call. A decision terminal must never be
            -- stranded by it.
            Bridge.move_card_to_hand = function()
                error("simulated CLR fault")
            end
            drag("card_boom", "player1", "Unmake")

            assert.has_no.errors(function()
                Bridge.release_spell_drop()
            end)
            assert.is_nil(Bridge._pending_spell_drop)
        end)

        it("places the card in the owner's hand zone through the real move path", function()
            -- The REAL Bridge.move_card_to_hand / _place_card_obj_in_hand, not
            -- the recorder stub -- so the helper is proved against the shipped
            -- placement code, not against a fixture of itself.
            Bridge.move_card_to_hand = REAL_MOVE_CARD_TO_HAND

            local hand_pos = { x = 0, y = 2, z = -28 }
            local mock_hz = _tts_mock.make_object({
                guid = "hz",
                getPosition = function()
                    return hand_pos
                end,
            })
            local moved_to
            local card = _tts_mock.make_object({
                guid = "physcard",
                setPositionSmooth = function(pos)
                    moved_to = pos
                end,
            })
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                elseif guid == "physcard" then
                    return card
                end
                return nil
            end

            Bridge.capture_spell_drop("physcard", "player1", "Unmake")
            assert.is_true(Bridge.release_spell_drop())

            assert.is_table(moved_to)
            assert.are.equal(hand_pos.x, moved_to.x)
            assert.are.equal(hand_pos.z, moved_to.z)
            assert.is_nil(Bridge._pending_spell_drop)
        end)
    end)

    -- ============================================================
    -- 7. NON-REGRESSION: the paths that must KEEP sending the card to the
    --    discard pile. Returning the card here would be an active bug.
    -- ============================================================

    describe("non-regression -- casts that DID happen still discard", function()
        it("a resolved cast still consumes the capture into the discard pile", function()
            -- Events.reset() in before_each drops Bridge's own listeners; the
            -- discard move IS that listener, so re-attach it.
            Bridge.register_event_handlers()
            State.players.player1.hand = { "Pact of Demise" }
            drag("card_resolved", "player1", "Pact of Demise")

            Phases._action_spell("player1", "Pact of Demise", nil)

            assert.are.equal(0, #returned, "a legal cast must never fly its card back to hand")
            assert.are.equal(1, #discarded, "the on_spell_resolved listener must still move it to discard")
            assert.are.equal("card_resolved", discarded[1].guid)
            assert.is_nil(Bridge._pending_spell_drop)
        end)

        it("a NESTED picker cancel must not yank the outer dragged card home", function()
            -- The shape that legacies:917/3773, spells_swift:982, phases:3375
            -- and phases:3795 all share: a caller supplies its OWN on_cancel
            -- while an outer drag's capture is legitimately in flight. If the
            -- return were wired into the three bare on_cancel() CALL SITES
            -- instead of the default closure, this would fire and produce the
            -- exact inverse of the reported bug.
            drag("card_outer", "player1", "Unmake")

            local inner_cancelled = false
            Phases._prompt_spell_target("player1", "Unmake", Spells.DEFINITIONS["Unmake"], {
                on_cancel = function()
                    inner_cancelled = true
                end,
            })
            answer("cancel")

            assert.is_true(inner_cancelled, "the caller's own continuation must still run")
            assert.are.equal(0, #returned, "the OUTER capture belongs to a cast that is still in flight")
            assert.is_not_nil(Bridge._pending_spell_drop, "the outer capture must stay armed")
        end)

        -- The two tests below exist because an INDEPENDENT VERIFIER proved the
        -- narrowness of these guards was unfenced: it widened each one and the
        -- whole 4354-test suite stayed green. The guards were already correct
        -- and already carried comments arguing for their narrowness -- but an
        -- argument in a comment is not a fence, and the next author to "simplify"
        -- either of them would have been told nothing.

        it("a COUNTERED cast keeps its card -- the discard already owns it", function()
            -- A countered spell reports {valid = true, cancelled = true}, still
            -- fires on_spell_resolved, and its card belongs in the DISCARD: it
            -- was legally played and the echo was spent. Widening the refusal
            -- seam from `not result.valid` to also catch `result.cancelled`
            -- would fly that card home and fight a move that already happened,
            -- leaving it physically in hand and logically in the discard.
            local orig = Spells.play_spell
            Spells.play_spell = function(_pk, _card, _targets, cb)
                if cb then
                    cb({ valid = true, cancelled = true })
                end
                return { valid = true, cancelled = true }
            end

            State.players.player1.hand = { "Pact of Demise" }
            drag("card_countered", "player1", "Pact of Demise")
            Phases._action_spell("player1", "Pact of Demise", nil)

            Spells.play_spell = orig
            assert.are.equal(
                0,
                #returned,
                "a countered cast must NOT be returned to hand -- it was legally played and paid for"
            )
        end)

        it("the walk's abort must not release when a caller supplied its own on_cancel", function()
            -- Same rule as the nested-picker case above, one layer out. The
            -- walk's abort is gated on the DEFAULT branch only, so a future
            -- non-drag caller running the walk as a continuation cannot yank an
            -- outer cast's captured card. Nothing supplies opts today -- which
            -- is exactly why this needed pinning rather than trusting.
            drag("card_outer_walk", "player1", "Shatter")

            local caller_cancelled = false
            Phases._walk_target_slots("player1", "Shatter", Spells.DEFINITIONS["Shatter"], {
                on_cancel = function()
                    caller_cancelled = true
                end,
            })
            -- before_each seeds an enemy, so slot 1 raises a real picker.
            -- Cancelling it routes through the walk's abort with opts.on_cancel
            -- supplied -- the exact shape a future non-drag caller would take.
            answer("cancel")

            assert.is_true(caller_cancelled, "the caller's own continuation must still run")
            assert.are.equal(0, #returned, "the outer capture is not the walk's to release")
            assert.is_not_nil(Bridge._pending_spell_drop, "the outer capture must stay armed")
        end)
    end)
end)
