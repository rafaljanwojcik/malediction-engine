-- S34 Stage H -- the anchored `position` slot, at the DOOR and RENDER level.
--
-- WHAT IS UNDER TEST. The half of the position slot that B1's walk spec
-- (spec/s34_position_slot_spec.lua) deliberately does not touch: main.lua's
-- onObjectDrop route from a physical standee drag to the pending
-- `action_select_spell_slot_position` decision, and ui.lua's renderer +
-- Cancel row for that type. The walk spec answers every prompt through
-- State.resolve_decision; THIS file answers it the way a seat does -- by
-- dropping an object on the real global handler.
--
-- THE LOAD-BEARING SHAPE, pinned explicitly below: the dragged anchor is NOT
-- the active unit, and there may be a live current_activation of a DIFFERENT
-- unit (a reaction -- Rush of Salvation's responder dragging an ally while
-- the opponent's unit is mid-activation). TWO gates in main.lua would eat
-- that drop if the route keyed on the active unit: _enforce_placement_lock
-- (which snaps back any placed standee that is not the activated unit) and
-- _handle_action_unit_drop's activated-unit gate. The route must key on
-- Phases._pending_position_spell.unit_id -- the slot's own anchor -- at both.
--
-- Every walk here is driven through the REAL Phases._walk_target_slots so the
-- mode pair is armed the way production arms it; nothing seeds
-- Phases._action_mode by hand.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
-- The door-9 drive (S34 fix round [15]) runs a REAL attack into a REAL swift
-- offer, so the action/spell stack loads too -- the same set the defs spec
-- loads, in the same order.
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("bidding")
require("bridge")
require("terrain")
require("placement")
require("ui")
-- Stub Setup before main loads (main.lua calls Setup.init_ui).
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S34 position slot door and render", function()
    ---Every printToAll message, in order.
    local said
    ---Every UI.setAttribute call, in order ({id, attr, val}).
    local ui_calls
    ---Which walk terminal ran, in order: "targets" / "cancel" / "refused".
    local log
    ---The answers array on_targets received, or nil while none has.
    local got_answers
    ---Every Bridge.move_card_to_hand dispatch, in order.
    local returned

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

    ---The LAST setAttribute value written to (id, attr), or nil. Last, not
    ---first: _show_hud_prompt writes some attributes once per show, but a
    ---dispatch that showed twice in one test must report the final state.
    ---@param id string
    ---@param attr string
    ---@return string|nil
    local function last_attr(id, attr)
        for i = #ui_calls, 1, -1 do
            local c = ui_calls[i]
            if c.id == id and c.attr == attr then
                return c.val
            end
        end
        return nil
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
        Terrain.reset()
        Placement.reset()
        -- The placement state machine runs BEFORE the phase dispatch in
        -- onObjectDrop (and inside onDecisionBtn1) and swallows input while
        -- it is live. Every scenario here is post-setup.
        State.placement.stage = "done"
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        said, ui_calls, log, returned = {}, {}, {}, {}
        got_answers = nil
        -- _tts_mock snapshots the _G surface, so none of these can leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(returned, { pk = pk, guid = guid })
            return true
        end
        Bridge._card_owners = {}
        Bridge._pending_spell_drop = nil
        -- Units are bound to mock standees, not real TTS objects, so the
        -- button painters would throw or silently drop entries. The walk's
        -- routing is what is under test, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---A dropped standee. `moves` records every setPositionSmooth AND every
    ---setPosition the engine issues on it, so "did NOT move it" / "snapped it
    ---back" are assertable claims and not absences of evidence. Both methods
    ---feed ONE list: the accept-path snap is INSTANT by contract (TTS refuses
    ---a smooth move on an already-smooth-moving object — the method pin lives
    ---in s34_position_slot_spec), while the gates' snap-backs stay smooth;
    ---these door tests assert the movement itself, not the method.
    ---@param guid string
    ---@param pos table the getPosition answer ({x=, y=, z=})
    ---@return table obj, table moves
    local function make_standee(guid, pos)
        local moves = {}
        local obj = _tts_mock.make_object({
            guid = guid,
            type = "Generic",
            getPosition = function()
                return pos
            end,
            setPositionSmooth = function(p)
                table.insert(moves, p)
            end,
            setPosition = function(p)
                table.insert(moves, p)
            end,
        })
        return obj, moves
    end

    ---A dropped TTS Card (the s30 fixture shape).
    ---@param guid string
    ---@param name string
    ---@return table obj, table moves
    local function make_card(guid, name)
        local moves = {}
        local obj = _tts_mock.make_object({
            guid = guid,
            type = "Card",
            getName = function()
                return name
            end,
            getPosition = function()
                return { x = 1, y = 1, z = 1 }
            end,
            setPositionSmooth = function(pos)
                table.insert(moves, pos)
            end,
        })
        return obj, moves
    end

    ---A two-slot def: a unit slot naming the anchor, then the position slot.
    ---@return table def
    local function anchored_def()
        return {
            target_slots = {
                { kind = "unit", filter = "allies", prompt = "Probe -- choose an ally" },
                { kind = "position", prompt = "Probe -- drag the ally to the destination" },
            },
        }
    end

    ---Drive the standard two-slot def up to the position prompt through the
    ---REAL walk, so the mode pair is armed exactly the way production arms it.
    local function walk_to_position_prompt()
        State.add_test_unit({ unit_id = "a1", owner = "player1", guid = "guid_a1", position = { 2, 1, 3 } })
        Phases._walk_target_slots("player1", "Probe", anchored_def(), {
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
        })
        assert.is_not_nil(State.pending_decision, "fixture: the unit slot must open first")
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        State.resolve_decision({ target_id = "a1" })
        assert.is_not_nil(State.pending_decision, "fixture: the position slot must open")
        assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
        assert.are.equal("spell_pick_position", Phases._action_mode, "fixture: the walk must arm the drop mode")
    end

    -- ============================================================
    -- 1. The door. A dropped standee reaches the pending position decision
    --    through the real onObjectDrop, keyed on the slot's own anchor.
    -- ============================================================

    describe("the drop door", function()
        it("dropping the ANCHOR standee resolves the slot with the drop point and snaps the standee HOME", function()
            walk_to_position_prompt()
            local standee, moves = make_standee("guid_a1", { x = 4.25, y = 1, z = 6.5 })
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_a1" then
                    return standee
                end
                return nil
            end

            onObjectDrop("Red", standee)

            assert.are.same({ "targets" }, log, "the walk must finish off the drop, not strand or cancel")
            assert.are.equal("a1", got_answers[1])
            assert.are.same(
                { 4.25, 1, 6.5 },
                got_answers[2],
                "the destination is the {x, y, z} ARRAY the door builds from getPosition()"
            )
            -- S34 fix round [2] -- the NEW invariant, replacing the "no
            -- snap-back on the anchor drop" pin: the drag is an ANSWER, not a
            -- move. The walk snaps the anchor home AT accept, so every
            -- cast-fails-after-accept path (a counter-spell, an anchored
            -- Spell-Immunity ignore) leaves the board telling the truth; on
            -- success the RESOLVER moves the unit, and the standee glides
            -- home then to the destination.
            assert.are.equal(1, #moves, "exactly one snap-home, at accept")
            assert.are.equal(State.units.a1.position, moves[1], "to the unit's LOGICAL position")
            assert.is_nil(Phases._action_mode, "the walk's callback clears the mode pair on accept")
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("fires for a NON-active anchor while a DIFFERENT unit holds a live activation", function()
            -- 🔴 THE REACTION SHAPE, the whole point of the stage: Rush of
            -- Salvation's responder drags an ALLY while the OPPONENT's unit is
            -- mid-activation. Both the placement lock and the activated-unit
            -- gate key on State.current_activation and would snap this drag
            -- back; the position route must key on the slot's own anchor
            -- (Phases._pending_position_spell.unit_id) at both doors.
            walk_to_position_prompt()
            State.add_test_unit({ unit_id = "e1", owner = "player2", guid = "guid_e1", position = { 10, 1, 10 } })
            State.current_activation = { unit_id = "e1", player_key = "player2", ap = 2 }
            local standee, moves = make_standee("guid_a1", { x = 3, y = 1, z = 3 })
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_a1" then
                    return standee
                end
                return nil
            end

            onObjectDrop("Red", standee)

            assert.are.same({ "targets" }, log, "the anchor drag must resolve even though e1 is the active unit")
            assert.are.same({ 3, 1, 3 }, got_answers[2])
            -- Neither active-unit gate may snap this drag back as a REFUSAL;
            -- the one move is the walk's own snap-home at accept (fix [2]).
            assert.are.equal(1, #moves, "one move only -- the accept's snap-home, not a gate's snap-back")
            assert.are.equal(State.units.a1.position, moves[1])
        end)

        it("the ACTIVE unit's standee is a stray during the pick: snap back, no resolve", function()
            -- The counterweight to the reaction test: the one standee the
            -- pre-S34 gates would have let THROUGH (act.unit_id == uid) must
            -- not answer a slot whose anchor is somebody else.
            walk_to_position_prompt()
            State.add_test_unit({ unit_id = "e1", owner = "player2", guid = "guid_e1", position = { 10, 1, 10 } })
            State.current_activation = { unit_id = "e1", player_key = "player2", ap = 2 }
            local standee, moves = make_standee("guid_e1", { x = 8, y = 1, z = 8 })

            onObjectDrop("Blue", standee)

            assert.are.same({}, log, "no walk terminal may run off a stray drag")
            assert.is_not_nil(State.pending_decision, "the position prompt must survive the stray")
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal("spell_pick_position", Phases._action_mode, "and the mode must stay armed")
            assert.are.equal(1, #moves, "the stray must be snapped back")
            assert.are.equal(State.units.e1.position, moves[1], "to its own logical position")
        end)

        it("a bystander standee snaps back without resolving", function()
            walk_to_position_prompt()
            State.add_test_unit({ unit_id = "b1", owner = "player1", guid = "guid_b1", position = { 5, 1, 5 } })
            local standee, moves = make_standee("guid_b1", { x = 7, y = 1, z = 7 })

            onObjectDrop("Red", standee)

            assert.are.same({}, log)
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal(1, #moves, "a non-anchor standee must be snapped back")
            assert.are.equal(State.units.b1.position, moves[1])
        end)

        it("a CARD dropped during the pick is refused by the S30 branch, not resolved", function()
            -- Non-regression (S30 review F4 / B1's STRANDING_TYPES row): this
            -- passes on the pre-S34 door too and must KEEP passing -- the
            -- standee-gate change must not widen the Card path.
            State.players.player1.hand = { "Unmake" }
            walk_to_position_prompt()
            local card = make_card("p1_unmake_pos", "Unmake")
            Bridge._card_owners["p1_unmake_pos"] = "player1"

            onObjectDrop("Red", card)

            assert.is_true(
                said_anything_about("Finish the current prompt"),
                "the refusal must speak; saw: " .. table.concat(said, " | ")
            )
            assert.are.equal(1, #returned, "the card must be sent home")
            assert.are.same({}, log, "a card can never answer a POSITION slot")
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.is_nil(Bridge._pending_spell_drop, "and must not arm a spell capture")
        end)
    end)

    -- ============================================================
    -- 1b. A LEAKED mode pair (S34 fix round [1]). The pair can outlive its
    --     decision -- a depth-cap give-up or a mid-walk displacement clears
    --     the slot without the callback or on_refused running -- so BOTH
    --     doors additionally key on a live pending decision of the position
    --     type, the granted sibling's self-disarming shape. A leak then
    --     heals instead of leaving the anchor permanently lock-exempt.
    -- ============================================================

    describe("a leaked mode pair", function()
        local function leak_pair()
            State.add_test_unit({ unit_id = "a1", owner = "player1", guid = "guid_a1", position = { 2, 1, 3 } })
            Phases._action_mode = "spell_pick_position"
            Phases._pending_position_spell = { unit_id = "a1" }
        end

        it("with NO decision pending, the anchor's drop does not pass the placement lock", function()
            -- Pre-fix this fell through main.lua's bare `if not d then return`
            -- with the standee left mid-board: physical and logical positions
            -- desynced, which the pre-S34 lock made impossible.
            leak_pair()
            local standee, moves = make_standee("guid_a1", { x = 9, y = 1, z = 9 })

            onObjectDrop("Red", standee)

            assert.are.equal(1, #moves, "the lock must snap the anchor back -- the exemption died with the decision")
            assert.are.equal(State.units.a1.position, moves[1])
        end)

        it("with an UNRELATED gated decision pending, the drop resolves nothing and snaps back", function()
            -- Pre-fix the anchor's drop consumed the unrelated prompt with
            -- { destination = ... } through the position branch. What pins
            -- this scenario post-fix is the LOCK layer: the exemption died
            -- with the decision, so _enforce_placement_lock snaps the drop
            -- before _handle_action_unit_drop ever runs (the drop-branch
            -- key's own cover is the active-anchor test below, where the
            -- lock legitimately lets the drop through).
            leak_pair()
            local resolved
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            local standee, moves = make_standee("guid_a1", { x = 9, y = 1, z = 9 })

            onObjectDrop("Red", standee)

            assert.is_nil(resolved, "the lock must refuse the drop -- the exemption died with the decision")
            assert.is_not_nil(State.pending_decision, "the prompt must survive the stray drop")
            assert.are.equal(1, #moves, "and the standee goes home")
            assert.are.equal(State.units.a1.position, moves[1])
        end)

        it("whose anchor is the ACTIVE unit, the drop is an ordinary move, not a position answer", function()
            -- The independent verifier's finding (S34, B5): the test above
            -- cannot cover the drop branch's own d.type key, because the
            -- fixed lock intercepts its drop first -- the two keys of fix [1]
            -- shadow each other there. Here the anchor IS the active unit
            -- (legal: Telekinesis anchors any_unit), so the drop passes the
            -- lock through the active-unit exemption and reaches the
            -- dispatch. An ungated position branch would consume it as
            -- { destination = ... }; the real branch must stand down on the
            -- foreign decision type and let the MOVE dispatch answer.
            leak_pair()
            State.current_activation = { unit_id = "a1", ap = 2 }
            local resolved
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            local standee = make_standee("guid_a1", { x = 9, y = 1, z = 9 })

            onObjectDrop("Red", standee)

            assert.is_not_nil(resolved, "the active unit's drop must reach the move dispatch")
            assert.are.equal(
                "move",
                resolved.action,
                "a leaked pair must not turn the active unit's drag into a bare {destination} answer"
            )
            assert.are.same({ 9, 1, 9 }, resolved.destination)
        end)
    end)

    -- ============================================================
    -- 2. The renderer. Without a show-chain arm the raise is REFUSED by
    --    main.lua's hook (show returns false), and the cast unwinds with
    --    nothing on screen -- the S24 Stage 8 failure, one kind later.
    -- ============================================================

    describe("the renderer", function()
        ---@param extra? table merged over the default context
        ---@return table
        local function position_decision(extra)
            -- S34 fix round [4]: def prompts carry the BOUNDS parenthetical
            -- only -- the renderer appends the one drag instruction, naming
            -- the concrete standee. The fixture models that convention.
            local ctx = {
                card_name = "Probe",
                prompt = 'Probe (within 5")',
                unit_id = "a1",
            }
            for k, v in pairs(extra or {}) do
                ctx[k] = v
            end
            return { type = "action_select_spell_slot_position", player_key = "player1", context = ctx }
        end

        before_each(function()
            State.add_test_unit({ unit_id = "a1", owner = "player1", card_name = "Loyal Screen" })
        end)

        it("UI_Decision.show reaches a handler instead of the 'no UI handler' refusal", function()
            local ok = UI_Decision.show(position_decision())

            assert.is_true(ok, "show() fell through to the 'no UI handler' arm")
            assert.is_false(
                said_anything_about("no UI handler"),
                "the refusal line must not print; saw: " .. table.concat(said, " | ")
            )
        end)

        it("names the slot's prompt AND the anchor standee to drag, with a live Cancel", function()
            UI_Decision.show(position_decision())

            local text = last_attr("enginePromptText", "text")
            assert.is_not_nil(text, "nothing was painted")
            assert.truthy(text:find('Probe (within 5")', 1, true), "the def's own prompt must lead: " .. text)
            assert.truthy(
                text:find("Loyal Screen", 1, true),
                "the anchor's card name tells the seat WHICH standee: " .. text
            )
            -- S34 fix round [4]: exactly ONE drag instruction on the line --
            -- the renderer's. A def prompt carrying its own "drag ..." clause
            -- painted the instruction twice, dash-mixed.
            local _, drag_count = text:gsub("drag", "")
            assert.are.equal(1, drag_count, "one drag instruction only: " .. text)
            assert.are.equal("true", last_attr("enginePromptBtn1", "active"))
            assert.are.equal("Cancel", last_attr("enginePromptBtn1", "text"))
            assert.are.equal("false", last_attr("enginePromptBtn2", "active"), "one button only -- the drop answers")
            -- S34 fix round [6]: the skill-position sibling's "no second
            -- skill or relic can fire mid-pick" defense, pinned -- deleting
            -- either hide left the whole suite green.
            assert.are.equal("false", last_attr("engineSkills", "active"), "the skills panel must hide mid-pick")
            assert.are.equal("false", last_attr("engineActiveRelics", "active"), "the relics panel too")
        end)

        it("falls back to 'the unit' when the anchor is not in State.units", function()
            UI_Decision.show(position_decision({ unit_id = "ghost" }))

            local text = last_attr("enginePromptText", "text")
            assert.truthy(text:find("the unit", 1, true), "a missing anchor must not crash the render: " .. text)
        end)

        it("suppresses the Cancel on a compelled slot and says so on screen", function()
            -- 🔴 Spelled as an `if` in the renderer, NOT
            -- `ctx.mandatory and nil or "Cancel"` -- that idiom paints "Cancel"
            -- in BOTH cases (`true and nil` is nil, `nil or "Cancel"` falls
            -- through), which is exactly what the active=false half here
            -- catches. Same trap _show_action_select_spell_target documents.
            UI_Decision.show(position_decision({ mandatory = true }))

            assert.are.equal("false", last_attr("enginePromptBtn1", "active"), "a compelled slot may not be declined")
            local text = last_attr("enginePromptText", "text")
            assert.truthy(text:find("cannot be declined", 1, true), "no disclosure on the compelled prompt: " .. text)
        end)

        it("an ordinary slot does NOT claim it is compelled", function()
            UI_Decision.show(position_decision())

            local text = last_attr("enginePromptText", "text")
            assert.is_nil(text:find("cannot be declined", 1, true), "false compulsion on an ordinary pick: " .. text)
        end)
    end)

    -- ============================================================
    -- 3. The Cancel row. A rendered prompt with no DECISION_BTN_CHOICES
    --    entry is a painted button that resolves nothing -- both HUD
    --    buttons dead, and only a drop able to answer.
    -- ============================================================

    describe("the cancel row", function()
        it("onDecisionBtn1 resolves the bare string 'cancel'", function()
            local resolved, called = nil, false
            State.pending_decision = {
                type = "action_select_spell_slot_position",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                    called = true
                end,
            }

            onDecisionBtn1()

            assert.is_true(called, "btn1 has no DECISION_BTN_CHOICES entry -- dead button")
            assert.are.equal("cancel", resolved, "the walk's callback keys its decline on this exact string")
        end)

        it("clicking Cancel on the REAL walk declines the slot and snaps the anchor home", function()
            local snapped = {}
            local standee = _tts_mock.make_object({
                guid = "guid_a1",
                setPositionSmooth = function(pos)
                    table.insert(snapped, pos)
                end,
            })
            -- _tts_mock snapshots _G.getObjectFromGUID, so this cannot leak.
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_a1" then
                    return standee
                end
                return nil
            end
            walk_to_position_prompt()

            onDecisionBtn1()

            assert.are.same({ "cancel" }, log, "the HUD Cancel must reach the walk's decline path")
            assert.is_nil(Phases._action_mode, "the mode pair must be cleared on the way out")
            assert.is_nil(Phases._pending_position_spell)
            assert.are.equal(1, #snapped, "the anchor standee must come home on a decline")
            assert.are.equal(State.units.a1.position, snapped[1])
        end)
    end)

    -- ============================================================
    -- 4. The door-9 composition, driven end to end (S34 fix round [15]).
    --    Everything above verifies fragments; this is the seam none of
    --    them cross: a REAL attack opens the attack_declared window, the
    --    swift offer names Rush of Salvation the way the HUD click does,
    --    door 9 walks the SHIPPED def, and the destination arrives through
    --    the REAL onObjectDrop -- then the resolver redirects the attack.
    -- ============================================================

    describe("door 9 end to end: Rush of Salvation", function()
        it("perform_attack -> swift offer -> walk -> onObjectDrop -> redirected resolver", function()
            -- The proven geometry from the defs spec: defender and absorber
            -- rims 0.4" apart at the drop, adjacent-but-not-overlapping.
            State.add_test_unit({ unit_id = "u1", owner = "player1", guid = "guid_u1", position = { 0, 0, 0 } })
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation("u1")
            State.add_test_unit({ unit_id = "t1", owner = "player2", guid = "guid_t1", position = { 0.5, 0, 0 } })
            State.add_test_unit({ unit_id = "a1", owner = "player2", guid = "guid_a1", position = { 2, 0, 0 } })
            table.insert(State.players.player2.hand, "Rush of Salvation")
            State.players.player2.echo = 10
            Combat._die_override = 15
            local results = {}

            Actions.perform_attack("u1", "t1", "melee", function(r)
                table.insert(results, r)
            end)

            assert.is_not_nil(State.pending_decision, "the attack_declared window must offer the swift")
            assert.are.equal("swift_reaction", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key, "at the RESPONDER's seat")
            -- The HUD slot click resolves { card_name = ... } and nothing
            -- else -- door 9's walk collects the rest.
            State.resolve_decision({ card_name = "Rush of Salvation" })

            assert.are.equal("action_select_spell_target", State.pending_decision.type, "slot 1: the absorber")
            State.resolve_decision({ target_id = "a1" })

            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type, "slot 2: the drag")
            local standee = make_standee("guid_a1", { x = 2.4, y = 0, z = 0 })

            onObjectDrop("Blue", standee)

            assert.are.equal(1, #results, "the interrupted attack must resume and complete")
            assert.is_true(results[1].valid)
            assert.are.equal(5, State.units.t1.health, "the ORIGINAL target takes nothing -- redirected")
            assert.is_true(State.units.a1.health < 5, "the absorber takes the hit")
            assert.are.same({ 2.4, 0, 0 }, State.units.a1.position, "after its 2xSPD move to the drop point")
            assert.are.equal(7, State.players.player2.echo, "3 echo charged exactly once")
            assert.are.equal("Rush of Salvation", State.players.player2.discard[1])
            assert.is_nil(Phases._action_mode, "the mode pair is cleared on the way out")
            assert.is_nil(Phases._pending_position_spell)
        end)
    end)
end)
