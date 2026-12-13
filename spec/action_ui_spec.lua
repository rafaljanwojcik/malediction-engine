-- Tests for Phase 2H-6: Action Phase UI
-- Covers orchestration, bridge unit ops, decision handlers,
-- click handlers, onObjectDrop action, movement, attack, and spell flows.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("engagement")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("phases")
require("bidding")
require("bridge")
require("ui")

-- Stub Setup before main loads
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
_G.Setup.populate_decks_from_table = _G.Setup.populate_decks_from_table or function() end

require("main")

-- ============================================================
-- Helpers
-- ============================================================

---Create a minimal unit in State.units.
---@param uid string
---@param owner string
---@param opts table|nil
---@return string uid
local function make_unit(uid, owner, opts)
    opts = opts or {}
    State.units[uid] = {
        guid = opts.guid or ("guid_" .. uid),
        card_name = opts.card_name or uid,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        exhausted = opts.exhausted or false,
        health = opts.health or 5,
        max_health = opts.max_health or 5,
        conditions = {},
        attachments = {},
        deployed_this_round = false,
        stats = opts.stats or { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
        skills = opts.skills or {},
    }
    return uid
end

---Capture decisions for synchronous testing.
---Returns a table that collects all decisions set via State.set_pending_decision.
local function capture_decisions()
    local decisions = {}
    State._on_pending_decision = function(d)
        table.insert(decisions, d)
        UI_Decision.show(d)
    end
    return decisions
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

describe("Action Phase UI", function()
    local original_getObjectFromGUID

    before_each(function()
        State.init()
        Events.reset()
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = {
            last_player = nil,
            player1_done = false,
            player2_done = false,
        }
        Bridge._unit_buttons = {}
        Bridge._bid_zone_guids = { player1 = nil, player2 = nil }
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }
        Phases._action_mode = nil

        -- Stub HudCompat (required by Actions.begin_activation)
        _G.HudCompat = _G.HudCompat or {}
        _G.HudCompat.set_activated = _G.HudCompat.set_activated or function() end

        original_getObjectFromGUID = _G.getObjectFromGUID
        _G.printToAll = spy.new(function() end)
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
    end)

    -- ============================================================
    -- Orchestration tests
    -- ============================================================

    describe("Orchestration", function()
        it("start_action_phase prompts initiative player", function()
            make_unit("u1", "player1")
            make_unit("u2", "player2")

            local decisions = capture_decisions()
            Phases.start_action_phase()

            assert.is_true(#decisions >= 1)
            assert.are.equal("action_select_unit", decisions[1].type)
            assert.are.equal("player1", decisions[1].player_key)
        end)

        it("start_action_phase auto-advances when no units", function()
            -- No units at all
            local advanced = false
            local old_advance = Phases.advance
            Phases.advance = function()
                advanced = true
                return "end_phase"
            end
            Phases.start_action_phase()
            Phases.advance = old_advance
            assert.is_true(advanced)
        end)

        it("auto-passes player with no activatable units", function()
            make_unit("u1", "player1", { exhausted = true })
            make_unit("u2", "player2")

            local decisions = capture_decisions()
            Phases.start_action_phase()

            -- p1 has no refreshed units, should skip to p2
            local found_p2 = false
            for _, d in ipairs(decisions) do
                if d.type == "action_select_unit" and d.player_key == "player2" then
                    found_p2 = true
                end
            end
            assert.is_true(found_p2)
        end)

        it("alternates turns after activation ends", function()
            make_unit("u1", "player1")
            make_unit("u2", "player2")

            local decisions = capture_decisions()

            -- Simulate p1 activates u1 then ends
            Phases.start_action_phase()
            -- Auto-resolve: select u1
            State.resolve_decision({ unit_id = "u1" })

            -- Now we should have action_choose_action for u1
            -- End the activation
            Phases._action_execute({ action = "end" })

            -- Should get a handoff or prompt for player2
            local found_p2 = false
            for _, d in ipairs(decisions) do
                if d.player_key == "player2" then
                    found_p2 = true
                end
            end
            assert.is_true(found_p2)
        end)

        it("advances phase when both players done", function()
            make_unit("u1", "player1")

            -- Only p1 has a unit, p2 has none
            State.activation_order.player2_done = true

            local advanced = false
            local old_advance = Phases.advance
            Phases.advance = function()
                advanced = true
                return "end_phase"
            end

            -- Start and activate u1
            Phases.start_action_phase()
            State.resolve_decision({ unit_id = "u1" })
            Phases._action_execute({ action = "end" })

            Phases.advance = old_advance
            assert.is_true(advanced)
        end)

        it("handoff shown when switching players", function()
            make_unit("u1", "player1")
            make_unit("u2", "player2")

            local decisions = capture_decisions()
            Phases.start_action_phase()

            -- Select u1
            State.resolve_decision({ unit_id = "u1" })
            -- End activation
            Phases._action_execute({ action = "end" })

            -- No action_handoff decision: the overlay was removed when
            -- hot-seat auto-switching took over. Control goes straight to
            -- the next player's activate prompt.
            for _, d in ipairs(decisions) do
                assert.are_not.equal("action_handoff", d.type)
            end
            local found_select = false
            for _, d in ipairs(decisions) do
                if d.type == "action_select_unit" and d.player_key == "player2" then
                    found_select = true
                end
            end
            assert.is_true(found_select, "expected player2 activate prompt after end-activation handoff")
        end)

        it("_prompt_action shows targets on enemies", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            make_unit(
                "e1",
                "player2",
                { position = { 1, 1, 0 }, stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 } }
            )

            -- Mock validate functions to return valid for melee
            local orig_melee = Combat.validate_melee_attack
            Combat.validate_melee_attack = function(attacker, target)
                if attacker == "u1" and target == "e1" then
                    return { valid = true }
                end
                return { valid = false, reason = "test" }
            end

            Actions.begin_activation("u1")

            local decisions = capture_decisions()
            Phases._prompt_action()

            assert.is_true(#decisions >= 1)
            assert.are.equal("action_choose_action", decisions[1].type)
            local ctx = decisions[1].context
            assert.is_truthy(ctx.targets)
            assert.is_true(#ctx.targets > 0)

            Combat.validate_melee_attack = orig_melee
        end)

        it("_action_activate re-prompts on failure", function()
            make_unit("u1", "player1")
            -- Start an activation first so begin_activation fails
            Actions.begin_activation("u1")

            make_unit("u2", "player1")
            local decisions = capture_decisions()
            -- Try to activate u2 while u1 is active
            Phases._action_activate("player1", "u2")

            -- Should re-prompt
            local found_select = false
            for _, d in ipairs(decisions) do
                if d.type == "action_select_unit" then
                    found_select = true
                end
            end
            assert.is_true(found_select)

            -- Cleanup
            Actions.end_activation()
        end)

        -- Lane 3 (post-audit): _action_activate's "don't clobber a raised
        -- prompt" guard checks ONLY State.pending_decision, not
        -- State._decision_queue. A previous revision (Task B3 piece 5) also
        -- yielded on a non-empty queue, on the theory that a queued entry
        -- could otherwise be clobbered by the action_choose_action prompt.
        -- That theory was false and this test used to pin the resulting bug
        -- (asserting action_choose_action was NOT raised while the queue was
        -- non-empty) -- deleting the arm inverts the assertion: a queued
        -- entry lives in State._decision_queue, not the single
        -- pending_decision slot, so it cannot be clobbered and the action
        -- prompt must fire over it unconditionally. This also pins the
        -- audit's counterfactual: the queued entry survives the intervening
        -- action_choose_action set_pending_decision call intact, and is
        -- promoted normally by the next trailing drain (the same drain
        -- State.resolve_decision runs after every callback) -- no bespoke
        -- chain-back required.
        it(
            "still fires action_choose_action over a non-empty State._decision_queue, and the "
                .. "queued entry survives to be promoted by the next trailing drain",
            function()
                make_unit("u1", "player1")

                -- Simulate a decision enqueued by an on_activation_start
                -- handler that hasn't been promoted to State.pending_decision
                -- yet. Bypasses State.enqueue_decision deliberately: that
                -- call would auto-drain onto a nil pending_decision
                -- immediately, which would defeat the point of isolating
                -- this from the (much narrower) timing window where that
                -- race actually happens.
                table.insert(State._decision_queue, { type = "dummy_queued", callback = function() end })
                State.pending_decision = nil

                local decisions = capture_decisions()
                Phases._action_activate("player1", "u1")

                local found_choose = false
                for _, d in ipairs(decisions) do
                    if d.type == "action_choose_action" then
                        found_choose = true
                    end
                end
                assert.is_true(found_choose, "action_choose_action must fire even though a decision sits queued")
                assert.are.equal(1, #State._decision_queue)
                assert.are.equal("dummy_queued", State._decision_queue[1].type)

                -- Simulate action_choose_action resolving (the specific
                -- callback logic is irrelevant here -- only the trailing
                -- drain State.resolve_decision runs afterward matters).
                State.pending_decision = nil
                State._drain_decision_queue()

                assert.are.equal(0, #State._decision_queue)
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("dummy_queued", State.pending_decision.type)

                -- Cleanup: don't leak the fake entry or the open activation.
                State.pending_decision = nil
                State._decision_queue = {}
                Actions.end_activation()
            end
        )

        it("still fires the action prompt normally when the queue is empty (regression)", function()
            make_unit("u1", "player1")
            State._decision_queue = {}
            State.pending_decision = nil

            local decisions = capture_decisions()
            Phases._action_activate("player1", "u1")

            local found_choose = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    found_choose = true
                end
            end
            assert.is_true(found_choose)

            Actions.end_activation()
        end)

        -- Regression (formerly "Task B3 review fix, blocker"): a previous
        -- revision's queue-aware guard arm (since deleted, see Lane 3) had
        -- to DRAIN the queue before deciding whether to yield, not just
        -- check its length, or this exact reachable ordering would strand
        -- the seat: an on_activation_start-style handler enqueues a decision
        -- WHILE action_select_unit is still the live pending decision
        -- (enqueue_decision's own drain early-returns because
        -- pending_decision is set), so the entry sits
        -- queued-but-not-yet-promoted; the player then picks a unit,
        -- State.resolve_decision clears pending_decision and invokes the
        -- action_select_unit callback -> Phases._action_activate. Now that
        -- the guard checks only State.pending_decision, this ordering is no
        -- longer special-cased at all -- the queue's contents (including a
        -- stale entry a false revalidate will later drop) are simply
        -- irrelevant to whether the action prompt fires. Kept as a
        -- regression pin on that outcome.
        it(
            "still fires action_choose_action once the only queued entry is dropped by revalidate " .. "(regression)",
            function()
                make_unit("u1", "player1")

                local decisions = capture_decisions()
                State.set_pending_decision({
                    type = "action_select_unit",
                    player_key = "player1",
                    callback = function(choice)
                        if type(choice) == "table" and choice.unit_id then
                            Phases._action_activate("player1", choice.unit_id)
                        end
                    end,
                })

                -- Enqueue while action_select_unit is still live -- this drain
                -- attempt is a no-op (pending_decision is set), so the entry
                -- stays queued.
                State.enqueue_decision({
                    type = "dummy_stale",
                    revalidate = function()
                        return false
                    end,
                    callback = function() end,
                })
                assert.are.equal(1, #State._decision_queue)

                -- Player picks the unit.
                State.resolve_decision({ unit_id = "u1" })

                local found_choose = false
                for _, d in ipairs(decisions) do
                    if d.type == "action_choose_action" then
                        found_choose = true
                    end
                end
                assert.is_true(
                    found_choose,
                    "action_choose_action must still fire once the only queued entry is dropped by revalidate"
                )
                assert.is_not_nil(State.current_activation, "the unit should still be activated with a live prompt")

                Actions.end_activation()
            end
        )

        it("get_next_activating_player returns initiative player first", function()
            make_unit("u1", "player1")
            make_unit("u2", "player2")
            State.initiative = "player2"

            local next_pk = Actions.get_next_activating_player()
            assert.are.equal("player2", next_pk)
        end)

        it("get_next_activating_player returns nil when both done", function()
            State.activation_order.player1_done = true
            State.activation_order.player2_done = true

            local next_pk = Actions.get_next_activating_player()
            assert.is_nil(next_pk)
        end)

        it("get_next_activating_player continues single player when other is done", function()
            make_unit("u1", "player1")
            State.activation_order.player2_done = true

            local next_pk = Actions.get_next_activating_player()
            assert.are.equal("player1", next_pk)
        end)

        it("same player continues when other has passed", function()
            make_unit("u1", "player1")
            make_unit("u1b", "player1")
            -- p2 done
            State.activation_order.player2_done = true
            State.activation_order.last_player = "player1"

            local next_pk = Actions.get_next_activating_player()
            assert.are.equal("player1", next_pk)
        end)
    end)

    -- ============================================================
    -- Bridge unit operations
    -- ============================================================

    describe("Bridge unit ops", function()
        it("find_unit_by_guid returns correct unit_id", function()
            make_unit("u1", "player1", { guid = "abc123" })
            assert.are.equal("u1", Bridge.find_unit_by_guid("abc123"))
        end)

        it("find_unit_by_guid returns nil for unknown guid", function()
            assert.is_nil(Bridge.find_unit_by_guid("nonexistent"))
        end)

        it("find_unit_by_guid returns nil for nil input", function()
            assert.is_nil(Bridge.find_unit_by_guid(nil))
        end)

        it("move_unit updates position in State", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            Bridge.move_unit("u1", { 5, 1, 3 })
            assert.are.same({ 5, 1, 3 }, State.units.u1.position)
        end)

        -- S98 (owner: "every move" glides over 1.5 s): move_unit no longer
        -- hands the standee to setPositionSmooth; it glides it there with
        -- setPosition ticks (Wait.time runs inline in this mock).
        it("move_unit glides the TTS object onto the destination", function()
            make_unit("u1", "player1", { guid = "move_test" })
            local smooth_called = false
            local last = nil
            _G.getObjectFromGUID = function(guid)
                if guid == "move_test" then
                    return {
                        getGUID = function()
                            return "move_test"
                        end,
                        setPositionSmooth = function()
                            smooth_called = true
                        end,
                        setPosition = function(p)
                            last = p
                        end,
                        getPosition = function()
                            return { x = 0, y = 1, z = 0 }
                        end,
                        getRotation = function()
                            return { x = 0, y = 0, z = 0 }
                        end,
                        setRotation = function() end,
                        createButton = function() end,
                        getButtons = function()
                            return {}
                        end,
                        removeButton = function() end,
                    }
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.move_unit("u1", { 10, 1, 5 })
            assert.is_false(smooth_called)
            assert.are.equal(10, last and last.x)
            assert.are.equal(5, last and last.z)
        end)

        it("clear_unit_buttons empties tracked list", function()
            Bridge._unit_buttons = {
                { guid = "x", unit_id = "u1", btn_type = "activate" },
            }
            Bridge.clear_unit_buttons()
            assert.are.same({}, Bridge._unit_buttons)
        end)
    end)

    -- ============================================================
    -- Decision handlers
    -- ============================================================

    describe("Decision handlers", function()
        it("_show_action_select_unit shows prompt", function()
            local set_calls = {}
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(set_calls, { id = id, attr = attr, val = val })
            end

            UI_Decision._show_action_select_unit({
                type = "action_select_unit",
                player_key = "player1",
                context = { activatable = { { unit_id = "u1" }, { unit_id = "u2" } } },
            })

            -- Should have set enginePrompt to active
            local found_prompt = false
            for _, c in ipairs(set_calls) do
                if c.id == "enginePrompt" and c.attr == "active" and c.val == "true" then
                    found_prompt = true
                end
            end
            assert.is_true(found_prompt)
        end)

        it("_show_action_choose_action shows action hints without duplicating unit name + AP", function()
            -- Phase 2H-22: unit name and AP live in the engineActivation
            -- panel above the prompt; the bottom prompt only carries the
            -- action-mode hints to avoid the duplicate readout.
            local prompt_text = nil
            _G.UI.setAttribute = function(id, attr, val)
                if id == "enginePromptText" and attr == "text" then
                    prompt_text = val
                end
            end

            UI_Decision._show_action_choose_action({
                type = "action_choose_action",
                player_key = "player1",
                context = { card_name = "TestUnit", ap = 2, unit_id = "u1" },
            })

            assert.is_truthy(prompt_text)
            assert.is_truthy(prompt_text:find("Drop unit=Move"))
            assert.is_truthy(prompt_text:find("Click target=Attack"))
            assert.is_truthy(prompt_text:find("Drop spell=Cast"))
            assert.is_nil(prompt_text:find("TestUnit"), "prompt should not duplicate the unit name")
            assert.is_nil(prompt_text:find("AP:"), "prompt should not duplicate the AP readout")
        end)

        it("_show_action_choose_action surfaces charge mode prefix", function()
            local prompt_text = nil
            _G.UI.setAttribute = function(id, attr, val)
                if id == "enginePromptText" and attr == "text" then
                    prompt_text = val
                end
            end

            UI_Decision._show_action_choose_action({
                type = "action_choose_action",
                player_key = "player1",
                context = { card_name = "TestUnit", ap = 2, unit_id = "u1", mode = "charge" },
            })

            assert.is_truthy(prompt_text:find("CHARGE MODE"))
        end)

        it("_show_action_choose_action surfaces shift mode prefix", function()
            local prompt_text = nil
            _G.UI.setAttribute = function(id, attr, val)
                if id == "enginePromptText" and attr == "text" then
                    prompt_text = val
                end
            end

            UI_Decision._show_action_choose_action({
                type = "action_choose_action",
                player_key = "player1",
                context = { card_name = "TestUnit", ap = 2, unit_id = "u1", mode = "shift" },
            })

            assert.is_truthy(prompt_text:find("SHIFT MODE"))
        end)

        -- Single Minded HUD (Sweep S9): a status banner on the prompt + gated
        -- mode toggles (Shift hidden, Charge only while attack-kind is legal).
        describe("_show_action_choose_action Single Minded HUD", function()
            local prompt_text
            local attrs

            before_each(function()
                prompt_text = nil
                attrs = {}
                _G.UI.setAttribute = function(id, attr, val)
                    if id == "enginePromptText" and attr == "text" then
                        prompt_text = val
                    end
                    attrs[id] = attrs[id] or {}
                    attrs[id][attr] = val
                end
            end)

            it("uncommitted: banner shows move-OR-attack and hides Shift", function()
                UI_Decision._show_action_choose_action({
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {
                        card_name = "Uncaged Experiment",
                        ap = 2,
                        unit_id = "u1",
                        single_minded = true,
                        sm_choice = nil,
                        sm_free_available = true,
                    },
                })
                assert.is_truthy(prompt_text:find("SINGLE MINDED"))
                assert.is_truthy(prompt_text:lower():find("move or attack"))
                -- Shift is never legal under SM.
                assert.are.equal("false", attrs.enginePromptModeShift.active)
                -- Charge still legal while uncommitted.
                assert.are.equal("true", attrs.enginePromptModeCharge.active)
            end)

            it("move-locked: banner says move-locked, Charge hidden", function()
                UI_Decision._show_action_choose_action({
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {
                        card_name = "Uncaged Experiment",
                        ap = 2,
                        unit_id = "u1",
                        single_minded = true,
                        sm_choice = "move",
                        sm_free_available = true,
                    },
                })
                assert.is_truthy(prompt_text:lower():find("move%-locked"))
                assert.is_truthy(prompt_text:lower():find("free move"))
                -- Attack-kind illegal → Charge toggle hidden.
                assert.are.equal("false", attrs.enginePromptModeCharge.active)
                assert.are.equal("false", attrs.enginePromptModeShift.active)
            end)

            it("attack-locked: banner says attack-locked, Charge still shown", function()
                UI_Decision._show_action_choose_action({
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {
                        card_name = "Uncaged Experiment",
                        ap = 2,
                        unit_id = "u1",
                        single_minded = true,
                        sm_choice = "attack",
                        sm_free_available = false,
                    },
                })
                assert.is_truthy(prompt_text:lower():find("attack%-locked"))
                assert.are.equal("true", attrs.enginePromptModeCharge.active)
                assert.are.equal("false", attrs.enginePromptModeShift.active)
            end)
        end)

        it("_show_action_select_spell_target shows card name", function()
            local prompt_text = nil
            _G.UI.setAttribute = function(id, attr, val)
                if id == "enginePromptText" and attr == "text" then
                    prompt_text = val
                end
            end

            UI_Decision._show_action_select_spell_target({
                type = "action_select_spell_target",
                player_key = "player1",
                context = { card_name = "Twin Flames", valid_targets = { {}, {} }, max_targets = 2 },
            })

            assert.is_truthy(prompt_text)
            assert.is_truthy(prompt_text:find("Twin Flames"))
        end)
    end)

    -- ============================================================
    -- Click handlers
    -- ============================================================

    describe("Click handlers", function()
        it("onUnitActivateClick resolves with unit_id", function()
            make_unit("u1", "player1", { guid = "click_guid" })

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_select_unit",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "click_guid" })
            mock_obj.getGUID = function()
                return "click_guid"
            end

            onUnitActivateClick(mock_obj, "Red", false)
            assert.is_truthy(resolved_choice)
            assert.are.equal("u1", resolved_choice.unit_id)
        end)

        it("onUnitActivateClick rejects wrong player's unit", function()
            make_unit("u1", "player2", { guid = "enemy_guid" })

            State.pending_decision = {
                type = "action_select_unit",
                player_key = "player1",
                context = {},
                callback = function() end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "enemy_guid" })
            mock_obj.getGUID = function()
                return "enemy_guid"
            end

            onUnitActivateClick(mock_obj, "Red", false)
            -- Should NOT have resolved (pending_decision still set)
            assert.is_truthy(State.pending_decision)
        end)

        it("onUnitActivateClick ignores outside action phase", function()
            State.current_phase = "deploy"
            make_unit("u1", "player1", { guid = "g1" })
            State.pending_decision = {
                type = "action_select_unit",
                player_key = "player1",
                context = {},
                callback = function() end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "g1" })
            mock_obj.getGUID = function()
                return "g1"
            end

            onUnitActivateClick(mock_obj, "Red", false)
            assert.is_truthy(State.pending_decision)
        end)

        it("onUnitTargetClick resolves attack", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2", { guid = "target_guid" })
            Bridge._unit_buttons = {
                { guid = "target_guid", unit_id = "e1", attack_type = "melee", btn_type = "attack" },
            }

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "target_guid" })
            mock_obj.getGUID = function()
                return "target_guid"
            end

            onUnitTargetClick(mock_obj, "Red", false)
            assert.is_truthy(resolved_choice)
            assert.are.equal("attack", resolved_choice.action)
            assert.are.equal("e1", resolved_choice.target_id)
            assert.are.equal("melee", resolved_choice.attack_type)
        end)

        it("onUnitTargetClick resolves charge pick target during drag-charge", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2", { guid = "pick_e1" })
            make_unit("e2", "player2", { guid = "pick_e2" })
            Bridge._unit_buttons = {
                { guid = "pick_e1", unit_id = "e1", attack_type = "melee", btn_type = "charge_pick" },
                { guid = "pick_e2", unit_id = "e2", attack_type = "melee", btn_type = "charge_pick" },
            }

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_charge_pick_target",
                player_key = "player1",
                context = { unit_id = "u1", destination = { 10, 1, 0 }, candidates = { "e1", "e2" } },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "pick_e1" })
            mock_obj.getGUID = function()
                return "pick_e1"
            end

            onUnitTargetClick(mock_obj, "Red", false)
            assert.is_truthy(resolved_choice)
            assert.are.equal("e1", resolved_choice.target_id)
        end)

        -- Target-button charge was removed in Phase 2H-17 (charge drag-only)
        -- and came back in S237 round 2 as click-to-charge: in Charge mode a
        -- standee button never resolves an attack -- it goes to
        -- Phases.charge_click (spec/s238_charge_click_spec.lua).
        it("onUnitTargetClick in charge mode never resolves an attack; it goes to Phases.charge_click", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2", { guid = "tg2" })
            State.current_activation = { unit_id = "u1", player_key = "player1", ap = 2 }
            Bridge._unit_buttons = {
                { guid = "tg2", unit_id = "e1", attack_type = "melee", btn_type = "charge" },
            }
            Phases._action_mode = "charge"

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    resolved_choice = choice
                end,
            }
            local clicked = nil
            local orig_click = Phases.charge_click
            Phases.charge_click = function(uid, tid)
                clicked = { uid, tid }
            end

            local mock_obj = _tts_mock.make_object({ guid = "tg2" })
            mock_obj.getGUID = function()
                return "tg2"
            end

            onUnitTargetClick(mock_obj, "Red", false)
            Phases.charge_click = orig_click
            Phases._action_mode = nil
            assert.is_nil(resolved_choice, "no attack resolved")
            assert.are.same({ "u1", "e1" }, clicked)
        end)

        it("onUnitTargetClick resolves a granted attack with target_id + attack_type", function()
            make_unit("ally", "player1")
            make_unit("e1", "player2", { guid = "ga_target" })
            Bridge._unit_buttons = {
                { guid = "ga_target", unit_id = "e1", attack_type = "ranged", btn_type = "attack" },
            }

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_granted_attack_target",
                player_key = "player1",
                context = { unit_id = "ally", targets = { { unit_id = "e1", attack_type = "ranged" } } },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "ga_target" })
            mock_obj.getGUID = function()
                return "ga_target"
            end

            onUnitTargetClick(mock_obj, "Red", false)
            assert.is_truthy(resolved_choice)
            assert.are.equal("e1", resolved_choice.target_id)
            assert.are.equal("ranged", resolved_choice.attack_type)
        end)

        it("onUnitTargetClick resolves a granted-ap attack with target_id + attack_type", function()
            make_unit("ally", "player1")
            make_unit("e1", "player2", { guid = "gap_target" })
            Bridge._unit_buttons = {
                { guid = "gap_target", unit_id = "e1", attack_type = "melee", btn_type = "attack" },
            }

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_granted_ap_choose",
                player_key = "player1",
                context = { unit_id = "ally", ap_budget = 2, targets = { { unit_id = "e1", attack_type = "melee" } } },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "gap_target" })
            mock_obj.getGUID = function()
                return "gap_target"
            end

            onUnitTargetClick(mock_obj, "Red", false)
            assert.is_truthy(resolved_choice)
            assert.are.equal("e1", resolved_choice.target_id)
            assert.are.equal("melee", resolved_choice.attack_type)
        end)

        it("onUnitTargetClick ignores a granted-attack click on a non-target standee", function()
            make_unit("ally", "player1")
            make_unit("e1", "player2", { guid = "ga_painted" })
            make_unit("e2", "player2", { guid = "ga_unpainted" })
            -- Only e1 is painted as a target.
            Bridge._unit_buttons = {
                { guid = "ga_painted", unit_id = "e1", attack_type = "melee", btn_type = "attack" },
            }

            local resolved = false
            State.pending_decision = {
                type = "action_granted_attack_target",
                player_key = "player1",
                context = { unit_id = "ally", targets = { { unit_id = "e1", attack_type = "melee" } } },
                callback = function()
                    resolved = true
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "ga_unpainted" })
            mock_obj.getGUID = function()
                return "ga_unpainted"
            end

            onUnitTargetClick(mock_obj, "Red", false)
            assert.is_false(resolved)
        end)

        it("onUnitTargetClick resolves a cleave_attack with target_id + melee attack_type", function()
            make_unit("cleaver", "player1")
            make_unit("e1", "player2", { guid = "cleave_target" })
            Bridge._unit_buttons = {
                { guid = "cleave_target", unit_id = "e1", attack_type = "melee", btn_type = "attack" },
            }

            local resolved_choice = nil
            State.pending_decision = {
                type = "cleave_attack",
                player_key = "player1",
                context = { unit_id = "cleaver", targets = { { unit_id = "e1", attack_type = "melee" } } },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "cleave_target" })
            mock_obj.getGUID = function()
                return "cleave_target"
            end

            onUnitTargetClick(mock_obj, "Red", false)
            assert.is_truthy(resolved_choice)
            assert.are.equal("e1", resolved_choice.target_id)
            assert.are.equal("melee", resolved_choice.attack_type)
        end)

        it("onSpellTargetClick resolves with target_id", function()
            make_unit("e1", "player2", { guid = "st_guid" })

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "st_guid" })
            mock_obj.getGUID = function()
                return "st_guid"
            end

            onSpellTargetClick(mock_obj, "Red", false)
            assert.is_truthy(resolved_choice)
            assert.are.equal("e1", resolved_choice.target_id)
        end)

        it("Phase 2H-49: multi-target spell accumulates picks until max_targets reached", function()
            -- Regression: Twin Flames (max_targets=2) collapsed on the first
            -- click instead of accumulating. Two enemy units; clicking the
            -- first should NOT resolve, clicking the second should resolve
            -- with {targets={e1,e2}}.
            make_unit("e1", "player2", { guid = "mt_e1" })
            make_unit("e2", "player2", { guid = "mt_e2" })

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = {
                    card_name = "Twin Flames",
                    valid_targets = {
                        { unit_id = "e1", card_name = "e1" },
                        { unit_id = "e2", card_name = "e2" },
                    },
                    max_targets = 2,
                    selected = {},
                },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local function click(guid)
                local obj = _tts_mock.make_object({ guid = guid })
                obj.getGUID = function()
                    return guid
                end
                onSpellTargetClick(obj, "Red", false)
            end

            click("mt_e1")
            assert.is_nil(resolved_choice, "first click should NOT resolve")
            assert.are.same({ "e1" }, State.pending_decision.context.selected)

            click("mt_e2")
            assert.is_not_nil(resolved_choice, "second click should resolve when max_targets reached")
            assert.are.same({ "e1", "e2" }, resolved_choice.targets)
        end)

        it("Phase 2H-49: re-clicking an already-picked unit is ignored", function()
            make_unit("e1", "player2", { guid = "mt_e1" })
            make_unit("e2", "player2", { guid = "mt_e2" })

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = {
                    card_name = "Twin Flames",
                    valid_targets = {
                        { unit_id = "e1", card_name = "e1" },
                        { unit_id = "e2", card_name = "e2" },
                    },
                    max_targets = 2,
                    selected = {},
                },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local function click(guid)
                local obj = _tts_mock.make_object({ guid = guid })
                obj.getGUID = function()
                    return guid
                end
                onSpellTargetClick(obj, "Red", false)
            end

            click("mt_e1")
            click("mt_e1") -- duplicate — must NOT resolve and must NOT append
            assert.is_nil(resolved_choice)
            assert.are.same({ "e1" }, State.pending_decision.context.selected)
        end)

        it("Phase 2H-49: Done button (btn1) resolves multi-target with current selection", function()
            -- The "up to N" semantics: Twin Flames may target just one enemy.
            -- After a single pick, btn1 ("Done") must resolve with that pick;
            -- a Done click with zero picks is a no-op.
            make_unit("e1", "player2", { guid = "mt_e1" })

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = {
                    card_name = "Twin Flames",
                    valid_targets = { { unit_id = "e1", card_name = "e1" } },
                    max_targets = 2,
                    selected = {},
                },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            onDecisionBtn1()
            assert.is_nil(resolved_choice, "Done with zero picks is a no-op")

            -- Now pick one enemy then hit Done.
            local obj = _tts_mock.make_object({ guid = "mt_e1" })
            obj.getGUID = function()
                return "mt_e1"
            end
            onSpellTargetClick(obj, "Red", false)
            onDecisionBtn1()
            assert.is_not_nil(resolved_choice)
            assert.are.same({ "e1" }, resolved_choice.targets)
        end)

        it("Phase 2H-49: single-target spell still resolves on first click", function()
            -- Make sure the multi-target accumulator didn't regress single-target
            -- spells like Unmake (max_targets nil/1).
            make_unit("e1", "player2", { guid = "st1" })

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = {
                    card_name = "Unmake",
                    valid_targets = { { unit_id = "e1", card_name = "e1" } },
                    max_targets = 1,
                    selected = {},
                },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local obj = _tts_mock.make_object({ guid = "st1" })
            obj.getGUID = function()
                return "st1"
            end
            onSpellTargetClick(obj, "Red", false)
            assert.is_not_nil(resolved_choice)
            assert.are.equal("e1", resolved_choice.target_id)
        end)

        -- S11: shared sequential multi-target melee picker (Onslaught / Sweep).
        -- onUnitTargetClick accumulates into context.selected; onDecisionBtn1
        -- (Done) submits when min reached. Single-select skills (no
        -- max_targets > 1) resolve on first click as before.
        describe("multi-target skill picker (Onslaught / Sweep)", function()
            local repaint
            local function make_skill_decision(opts)
                local resolved = { choice = nil }
                State.pending_decision = {
                    type = "action_select_skill_target",
                    player_key = "player1",
                    context = {
                        unit_id = "atk",
                        skill_name = opts.skill_name,
                        valid_targets = opts.valid_targets,
                        max_targets = opts.max_targets,
                        min_targets = opts.min_targets,
                        distinct = opts.distinct,
                        selected = {},
                    },
                    callback = function(choice)
                        resolved.choice = choice
                    end,
                }
                return resolved
            end
            local function click(guid)
                local obj = _tts_mock.make_object({ guid = guid })
                obj.getGUID = function()
                    return guid
                end
                onUnitTargetClick(obj, "Red", false)
            end

            before_each(function()
                repaint = {}
                Bridge.show_attack_target_buttons = function(targets)
                    table.insert(repaint, targets)
                end
                Bridge.clear_unit_buttons = function() end
            end)

            it("Onslaught: 3 clicks on the same enemy resolve {A,A,A}", function()
                make_unit("a", "player2", { guid = "g_a" })
                local resolved = make_skill_decision({
                    skill_name = "Onslaught",
                    valid_targets = { { unit_id = "a", card_name = "a" } },
                    max_targets = 3,
                    min_targets = 1,
                    distinct = false,
                })
                click("g_a")
                assert.is_nil(resolved.choice, "1st click must not resolve")
                click("g_a")
                assert.is_nil(resolved.choice, "2nd click must not resolve")
                click("g_a")
                assert.are.same({ "a", "a", "a" }, resolved.choice.targets)
            end)

            it("Onslaught: A,A,B resolves {A,A,B} and re-paints the FULL set", function()
                make_unit("a", "player2", { guid = "g_a" })
                make_unit("b", "player2", { guid = "g_b" })
                local resolved = make_skill_decision({
                    skill_name = "Onslaught",
                    valid_targets = {
                        { unit_id = "a", card_name = "a" },
                        { unit_id = "b", card_name = "b" },
                    },
                    max_targets = 3,
                    min_targets = 1,
                    distinct = false,
                })
                click("g_a")
                -- repeats allowed → re-paint keeps both targets clickable
                assert.are.equal(2, #repaint[#repaint])
                click("g_a")
                click("g_b")
                assert.are.same({ "a", "a", "b" }, resolved.choice.targets)
            end)

            it("Sweep: re-clicking A is ignored; A then B resolves {A,B}; re-paint drops A", function()
                make_unit("a", "player2", { guid = "g_a" })
                make_unit("b", "player2", { guid = "g_b" })
                local resolved = make_skill_decision({
                    skill_name = "Sweep",
                    valid_targets = {
                        { unit_id = "a", card_name = "a" },
                        { unit_id = "b", card_name = "b" },
                    },
                    max_targets = 2,
                    min_targets = 2,
                    distinct = true,
                })
                click("g_a")
                assert.is_nil(resolved.choice)
                assert.are.same({ "a" }, State.pending_decision.context.selected)
                -- distinct → re-paint removes the picked A, leaving only B
                local last = repaint[#repaint]
                assert.are.equal(1, #last)
                assert.are.equal("b", last[1].unit_id)
                click("g_a") -- duplicate → no-op
                assert.is_nil(resolved.choice)
                assert.are.same({ "a" }, State.pending_decision.context.selected)
                click("g_b")
                assert.are.same({ "a", "b" }, resolved.choice.targets)
            end)

            it("clicks on non-valid standees are ignored", function()
                make_unit("a", "player2", { guid = "g_a" })
                make_unit("z", "player2", { guid = "g_z" })
                local resolved = make_skill_decision({
                    skill_name = "Onslaught",
                    valid_targets = { { unit_id = "a", card_name = "a" } },
                    max_targets = 3,
                    min_targets = 1,
                    distinct = false,
                })
                click("g_z")
                assert.is_nil(resolved.choice)
                assert.are.same({}, State.pending_decision.context.selected)
            end)

            it("single-select skill (max_targets 1) resolves with target_id on first click", function()
                make_unit("a", "player2", { guid = "g_a" })
                local resolved = make_skill_decision({
                    skill_name = "Smite",
                    valid_targets = { { unit_id = "a", card_name = "a" } },
                    max_targets = 1,
                    min_targets = 1,
                    distinct = false,
                })
                click("g_a")
                assert.are.equal("a", resolved.choice.target_id)
            end)

            it("onDecisionBtn1 Done: Onslaught {A} submits {targets={A}}", function()
                make_unit("a", "player2", { guid = "g_a" })
                local resolved = make_skill_decision({
                    skill_name = "Onslaught",
                    valid_targets = { { unit_id = "a", card_name = "a" } },
                    max_targets = 3,
                    min_targets = 1,
                    distinct = false,
                })
                click("g_a")
                assert.is_nil(resolved.choice)
                onDecisionBtn1()
                assert.are.same({ "a" }, resolved.choice.targets)
            end)

            it("onDecisionBtn1 Done: Sweep {A} is a no-op (min 2)", function()
                make_unit("a", "player2", { guid = "g_a" })
                local resolved = make_skill_decision({
                    skill_name = "Sweep",
                    valid_targets = {
                        { unit_id = "a", card_name = "a" },
                        { unit_id = "b", card_name = "b" },
                    },
                    max_targets = 2,
                    min_targets = 2,
                    distinct = true,
                })
                click("g_a")
                onDecisionBtn1()
                assert.is_nil(resolved.choice, "Done below min must be a no-op")
            end)

            it("onDecisionBtn1 Done: empty selection is a no-op", function()
                make_unit("a", "player2", { guid = "g_a" })
                local resolved = make_skill_decision({
                    skill_name = "Onslaught",
                    valid_targets = { { unit_id = "a", card_name = "a" } },
                    max_targets = 3,
                    min_targets = 1,
                    distinct = false,
                })
                onDecisionBtn1()
                assert.is_nil(resolved.choice)
            end)

            it("HUD: multi mode shows Done + Cancel with selection count", function()
                local labels = {}
                local prompt_text
                _G.UI.setAttribute = function(id, attr, val)
                    if id == "enginePromptText" and attr == "text" then
                        prompt_text = val
                    end
                    labels[id] = labels[id] or {}
                    labels[id][attr] = val
                end
                UI_Decision._show_action_select_skill_target({
                    type = "action_select_skill_target",
                    player_key = "player1",
                    context = {
                        skill_name = "Sweep",
                        valid_targets = { { unit_id = "a" }, { unit_id = "b" } },
                        max_targets = 2,
                        min_targets = 2,
                        selected = { "a" },
                    },
                })
                assert.is_truthy(prompt_text:find("1/2"), "expected running count in prompt")
                assert.are.equal("true", labels.enginePromptBtn1.active)
                assert.is_truthy(labels.enginePromptBtn1.text:find("Done"))
                assert.are.equal("true", labels.enginePromptBtn2.active)
            end)

            it("HUD: single mode shows Cancel only", function()
                local labels = {}
                _G.UI.setAttribute = function(id, attr, val)
                    labels[id] = labels[id] or {}
                    labels[id][attr] = val
                end
                UI_Decision._show_action_select_skill_target({
                    type = "action_select_skill_target",
                    player_key = "player1",
                    context = {
                        skill_name = "Smite",
                        valid_targets = { { unit_id = "a" } },
                        max_targets = 1,
                        min_targets = 1,
                    },
                })
                assert.are.equal("true", labels.enginePromptBtn1.active)
                assert.are.equal("Cancel", labels.enginePromptBtn1.text)
                assert.are.equal("false", labels.enginePromptBtn2.active)
            end)
        end)

        -- S11: granted-AP multi-target picker (Onslaught/Sweep inside Adrenaline
        -- / Unstoppable Rush). Same accumulation contract as the normal picker,
        -- decision type action_granted_ap_skill_target.
        describe("granted-AP multi-target skill picker", function()
            local repaint
            local function make_decision(opts)
                local resolved = { choice = nil }
                State.pending_decision = {
                    type = "action_granted_ap_skill_target",
                    player_key = "player1",
                    context = {
                        unit_id = "ally",
                        skill_name = opts.skill_name,
                        valid_targets = opts.valid_targets,
                        max_targets = opts.max_targets,
                        min_targets = opts.min_targets,
                        distinct = opts.distinct,
                        selected = {},
                    },
                    callback = function(choice)
                        resolved.choice = choice
                    end,
                }
                return resolved
            end
            local function click(guid)
                local obj = _tts_mock.make_object({ guid = guid })
                obj.getGUID = function()
                    return guid
                end
                onUnitTargetClick(obj, "Red", false)
            end

            before_each(function()
                repaint = {}
                Bridge.show_attack_target_buttons = function(targets)
                    table.insert(repaint, targets)
                end
                Bridge.clear_unit_buttons = function() end
            end)

            it("Sweep: re-clicking A ignored; A then B resolves {A,B}; re-paint drops A", function()
                make_unit("a", "player2", { guid = "g_a" })
                make_unit("b", "player2", { guid = "g_b" })
                local resolved = make_decision({
                    skill_name = "Sweep",
                    valid_targets = {
                        { unit_id = "a", card_name = "a" },
                        { unit_id = "b", card_name = "b" },
                    },
                    max_targets = 2,
                    min_targets = 2,
                    distinct = true,
                })
                click("g_a")
                assert.is_nil(resolved.choice)
                assert.are.equal(1, #repaint[#repaint])
                assert.are.equal("b", repaint[#repaint][1].unit_id)
                click("g_a") -- duplicate → no-op
                assert.are.same({ "a" }, State.pending_decision.context.selected)
                click("g_b")
                assert.are.same({ "a", "b" }, resolved.choice.targets)
            end)

            it("Onslaught: A,A,B resolves {A,A,B}", function()
                make_unit("a", "player2", { guid = "g_a" })
                make_unit("b", "player2", { guid = "g_b" })
                local resolved = make_decision({
                    skill_name = "Onslaught",
                    valid_targets = {
                        { unit_id = "a", card_name = "a" },
                        { unit_id = "b", card_name = "b" },
                    },
                    max_targets = 3,
                    min_targets = 1,
                    distinct = false,
                })
                click("g_a")
                click("g_a")
                click("g_b")
                assert.are.same({ "a", "a", "b" }, resolved.choice.targets)
            end)

            it("single-select (max 1) resolves with target_id on first click", function()
                make_unit("a", "player1", { guid = "g_a" })
                local resolved = make_decision({
                    skill_name = "Heal",
                    valid_targets = { { unit_id = "a", card_name = "a" } },
                    max_targets = 1,
                    min_targets = 1,
                    distinct = false,
                })
                click("g_a")
                assert.are.equal("a", resolved.choice.target_id)
            end)

            it("onDecisionBtn1 Done: Onslaught {A} submits, Sweep {A} no-op", function()
                make_unit("a", "player2", { guid = "g_a" })
                local resolved = make_decision({
                    skill_name = "Onslaught",
                    valid_targets = { { unit_id = "a", card_name = "a" } },
                    max_targets = 3,
                    min_targets = 1,
                    distinct = false,
                })
                click("g_a")
                onDecisionBtn1()
                assert.are.same({ "a" }, resolved.choice.targets)

                local resolved2 = make_decision({
                    skill_name = "Sweep",
                    valid_targets = {
                        { unit_id = "a", card_name = "a" },
                        { unit_id = "b", card_name = "b" },
                    },
                    max_targets = 2,
                    min_targets = 2,
                    distinct = true,
                })
                click("g_a")
                onDecisionBtn1()
                assert.is_nil(resolved2.choice, "Done below min must be a no-op")
            end)
        end)

        it("onToggleChargeMode toggles mode", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            assert.is_nil(Phases._action_mode)
            onToggleChargeMode()
            assert.are.equal("charge", Phases._action_mode)
            onToggleChargeMode()
            assert.is_nil(Phases._action_mode)
            Actions.end_activation()
        end)

        it("onToggleShiftMode toggles mode", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            assert.is_nil(Phases._action_mode)
            onToggleShiftMode()
            assert.are.equal("shift", Phases._action_mode)
            onToggleShiftMode()
            assert.is_nil(Phases._action_mode)
            Actions.end_activation()
        end)

        it("onToggleChargeMode refuses to enter with <2 AP", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            -- Drop AP below the 2 needed for charge.
            State.current_activation.ap = 1
            assert.is_nil(Phases._action_mode)
            onToggleChargeMode()
            assert.is_nil(Phases._action_mode, "should not have entered charge mode")
            assert.spy(_G.printToAll).was.called()
            Actions.end_activation()
        end)

        it("onToggleShiftMode refuses to enter with <2 AP", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            State.current_activation.ap = 1
            assert.is_nil(Phases._action_mode)
            onToggleShiftMode()
            assert.is_nil(Phases._action_mode, "should not have entered shift mode")
            assert.spy(_G.printToAll).was.called()
            Actions.end_activation()
        end)

        it("onToggleChargeMode allows exit regardless of AP", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            onToggleChargeMode()
            assert.are.equal("charge", Phases._action_mode)
            -- AP drops mid-activation (e.g. an action ate AP). Exit must still work.
            State.current_activation.ap = 0
            onToggleChargeMode()
            assert.is_nil(Phases._action_mode, "should have exited charge mode")
            Actions.end_activation()
        end)
    end)

    -- ============================================================
    -- onObjectDrop action phase
    -- ============================================================

    describe("onObjectDrop action phase", function()
        it("granted-move drop of the granted ally resolves with destination", function()
            make_unit("active", "player1")
            make_unit("ally", "player1", { guid = "ga_move_guid" })
            State.current_activation = { unit_id = "active", ap = 2, granted_actions = {} }
            Phases._action_mode = "granted_move"

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_granted_move",
                player_key = "player1",
                context = { unit_id = "ally" },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({ guid = "ga_move_guid", type = "Figurine" })
            mock_obj.getGUID = function()
                return "ga_move_guid"
            end
            mock_obj.getPosition = function()
                return { x = 7, y = 1, z = 2 }
            end

            onObjectDrop("Red", mock_obj)
            assert.is_truthy(resolved_choice)
            assert.are.same({ 7, 1, 2 }, resolved_choice.destination)
            Phases._action_mode = nil
        end)

        it("granted-move drop of a NON-granted standee snaps back without resolving", function()
            make_unit("active", "player1")
            make_unit("ally", "player1", { guid = "ga_ally_guid" })
            make_unit("other", "player1", { guid = "ga_other_guid", position = { 1, 1, 1 } })
            State.current_activation = { unit_id = "active", ap = 2, granted_actions = {} }
            Phases._action_mode = "granted_move"

            local resolved = false
            State.pending_decision = {
                type = "action_granted_move",
                player_key = "player1",
                context = { unit_id = "ally" },
                callback = function()
                    resolved = true
                end,
            }

            local snapped_to = nil
            local mock_obj = _tts_mock.make_object({ guid = "ga_other_guid", type = "Figurine" })
            mock_obj.getGUID = function()
                return "ga_other_guid"
            end
            mock_obj.getPosition = function()
                return { x = 9, y = 1, z = 9 }
            end
            mock_obj.setPositionSmooth = function(p)
                snapped_to = p
            end

            onObjectDrop("Red", mock_obj)
            assert.is_false(resolved)
            assert.is_not_nil(snapped_to)
            Phases._action_mode = nil
        end)

        it("standee drop resolves as move", function()
            make_unit("u1", "player1", { guid = "standee_guid" })
            Actions.begin_activation("u1")

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({
                guid = "standee_guid",
                type = "Figurine",
            })
            mock_obj.getGUID = function()
                return "standee_guid"
            end
            mock_obj.getPosition = function()
                return { x = 5, y = 1, z = 3 }
            end

            onObjectDrop("Red", mock_obj)
            assert.is_truthy(resolved_choice)
            assert.are.equal("move", resolved_choice.action)

            Actions.end_activation()
        end)

        it("standee drop in shift mode resolves as shift", function()
            make_unit("u1", "player1", { guid = "shift_guid" })
            Actions.begin_activation("u1")
            Phases._action_mode = "shift"

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({
                guid = "shift_guid",
                type = "Figurine",
            })
            mock_obj.getGUID = function()
                return "shift_guid"
            end
            mock_obj.getPosition = function()
                return { x = 3, y = 1, z = 2 }
            end

            onObjectDrop("Red", mock_obj)
            assert.are.equal("shift", resolved_choice.action)

            Actions.end_activation()
        end)

        it("standee drop in charge mode resolves as charge with destination", function()
            make_unit("u1", "player1", { guid = "charge_drop_guid" })
            Actions.begin_activation("u1")
            Phases._action_mode = "charge"

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_obj = _tts_mock.make_object({
                guid = "charge_drop_guid",
                type = "Figurine",
            })
            mock_obj.getGUID = function()
                return "charge_drop_guid"
            end
            mock_obj.getPosition = function()
                return { x = 7, y = 1, z = 4 }
            end

            onObjectDrop("Red", mock_obj)
            assert.is_truthy(resolved_choice)
            assert.are.equal("charge", resolved_choice.action)
            assert.is_truthy(resolved_choice.destination)
            assert.are.equal(7, resolved_choice.destination[1])
            assert.are.equal(4, resolved_choice.destination[3])

            Actions.end_activation()
        end)

        it("card drop in action phase resolves as spell", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            State.players.player1.hand = { "Twin Flames" }

            local resolved_choice = nil
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            local mock_card = _tts_mock.make_object({ type = "Card" })
            mock_card.getName = function()
                return "Twin Flames"
            end

            onObjectDrop("Red", mock_card)
            assert.is_truthy(resolved_choice)
            assert.are.equal("spell", resolved_choice.action)
            assert.are.equal("Twin Flames", resolved_choice.card_name)

            Actions.end_activation()
        end)

        it("spell card drop captures GUID for Bridge.capture_spell_drop", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            State.players.player1.hand = { "Twin Flames" }

            local capture_calls = {}
            local orig_capture = Bridge.capture_spell_drop
            Bridge.capture_spell_drop = function(guid, pk)
                table.insert(capture_calls, { guid = guid, pk = pk })
            end

            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function() end,
            }

            local mock_card = _tts_mock.make_object({
                type = "Card",
                guid = "twinflames_guid_42",
            })
            mock_card.getName = function()
                return "Twin Flames"
            end
            mock_card.getGUID = function()
                return "twinflames_guid_42"
            end

            onObjectDrop("Red", mock_card)

            Bridge.capture_spell_drop = orig_capture

            assert.are.equal(1, #capture_calls)
            assert.are.equal("twinflames_guid_42", capture_calls[1].guid)
            assert.are.equal("player1", capture_calls[1].pk)

            Actions.end_activation()
        end)

        it("non-spell card drop in action phase rejected", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            State.players.player1.hand = { "SomeUnit" }

            -- Add a mock entry in CARD_DB for a unit card
            local orig_db = _G.CARD_DB
            _G.CARD_DB = _G.CARD_DB or {}
            _G.CARD_DB["SomeUnit"] = { card_type = "unit", echo_cost = 2 }

            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function() end,
            }

            local mock_card = _tts_mock.make_object({ type = "Card" })
            mock_card.getName = function()
                return "SomeUnit"
            end

            onObjectDrop("Red", mock_card)
            -- Should NOT have resolved (still pending)
            assert.is_truthy(State.pending_decision)
            assert.spy(_G.printToAll).was.called()

            _G.CARD_DB = orig_db
            Actions.end_activation()
        end)

        it("wrong unit standee drop snaps back", function()
            make_unit("u1", "player1", { guid = "active_guid" })
            make_unit("u2", "player1", { guid = "other_guid", position = { 10, 1, 10 } })
            Actions.begin_activation("u1")

            local snapped_back = false
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function() end,
            }

            local mock_obj = _tts_mock.make_object({
                guid = "other_guid",
                type = "Figurine",
            })
            mock_obj.getGUID = function()
                return "other_guid"
            end
            mock_obj.setPositionSmooth = function()
                snapped_back = true
            end
            mock_obj.getPosition = function()
                return { x = 5, y = 1, z = 5 }
            end

            onObjectDrop("Red", mock_obj)
            assert.is_true(snapped_back)

            Actions.end_activation()
        end)

        it("ignores drops in non-action non-deploy phases", function()
            State.current_phase = "refresh"
            local mock_obj = _tts_mock.make_object({ type = "Card" })
            -- Should not error
            onObjectDrop("Red", mock_obj)
        end)
    end)

    -- ============================================================
    -- Movement flow
    -- ============================================================

    describe("Movement flow", function()
        it("valid move spends AP and updates position", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            Actions.begin_activation("u1")

            -- Mock movement validation to always pass
            local orig_validate = Movement.validate_move
            Movement.validate_move = function()
                return { valid = true }
            end
            -- Stub engagement
            local orig_engagement = Engagement.check_retaliation
            Engagement.check_retaliation = function()
                return { retaliators = {}, has_retaliators = false }
            end

            local initial_ap = State.current_activation.ap
            Phases._action_move("u1", { 5, 1, 3 })

            assert.are.equal(initial_ap - Config.AP_COST_MOVE, State.current_activation.ap)
            assert.are.same({ 5, 1, 3 }, State.units.u1.position)

            Movement.validate_move = orig_validate
            Engagement.check_retaliation = orig_engagement
            Actions.end_activation()
        end)

        it("invalid move re-prompts", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")

            local orig_validate = Movement.validate_move
            Movement.validate_move = function()
                return { valid = false, reason = "too far" }
            end

            local decisions = capture_decisions()
            Phases._action_move("u1", { 100, 1, 100 })

            -- Should re-prompt (action_choose_action)
            local found = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    found = true
                end
            end
            assert.is_true(found)

            Movement.validate_move = orig_validate
            Actions.end_activation()
        end)

        it("free move used before spending AP", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            Actions.begin_activation("u1")
            State.current_activation.free_move = true

            local orig_validate = Movement.validate_move
            Movement.validate_move = function()
                return { valid = true }
            end
            local orig_engagement = Engagement.check_retaliation
            Engagement.check_retaliation = function()
                return { retaliators = {}, has_retaliators = false }
            end

            local initial_ap = State.current_activation.ap
            Phases._action_move("u1", { 3, 1, 0 })

            -- AP should NOT have been spent (free move used instead)
            assert.are.equal(initial_ap, State.current_activation.ap)
            -- Free move consumed
            assert.is_false(State.current_activation.free_move)

            Movement.validate_move = orig_validate
            Engagement.check_retaliation = orig_engagement
            Actions.end_activation()
        end)

        it("move with nil destination re-prompts", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")

            local decisions = capture_decisions()
            Phases._action_move("u1", nil)

            local found = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    found = true
                end
            end
            assert.is_true(found)

            Actions.end_activation()
        end)

        it("move fails if no AP", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            Actions.begin_activation("u1")
            State.current_activation.ap = 0

            local orig_validate = Movement.validate_move
            Movement.validate_move = function()
                return { valid = true }
            end

            local decisions = capture_decisions()
            Phases._action_move("u1", { 5, 1, 0 })

            -- Should re-prompt
            local found = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    found = true
                end
            end
            assert.is_true(found)

            Movement.validate_move = orig_validate
            Actions.end_activation()
        end)

        -- ================================================================
        -- Phase 2H-16: stale-engagement retaliation-on-move.
        -- Live TTS never calls Engagement.update() after deploy or at the
        -- start of the action phase, so the first move in a round sees an
        -- empty _engaged_pairs and retaliation silently no-ops. _action_move
        -- must refresh engagement before check_retaliation.
        -- ================================================================

        it("move retaliates even when engagement was never pre-updated", function()
            local stats = { acc = 0, pow = "2/1", rng = 0, spd = 10, def = 10, hp = 10 }
            make_unit("mover", "player1", { position = { 0, 1, 0 }, stats = stats, health = 10, max_health = 10 })
            -- Engager adjacent (rim-to-rim 0.5" < 1" engagement range) but off
            -- the mover's straight-line path to (6, 0) so validate_move's
            -- §6.2 pass-through check doesn't reject the move.
            make_unit("engager", "player2", {
                position = { 0, 1, 2 },
                stats = { acc = 2, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
                health = 10,
                max_health = 10,
            })
            -- Deliberately NO Engagement.update() — reproduces post-deploy state.
            assert.is_false(Engagement.is_engaged("mover"))

            State.initiative = "player1"
            Actions.begin_activation("mover")

            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_pk, cb)
                cb(5)
            end
            local orig_apply = Combat.apply_damage
            Combat.apply_damage = function(_t, _a, _c, on_complete)
                if on_complete then
                    on_complete()
                end
            end

            local retaliated = false
            Events.on("on_retaliation_resolved", function()
                retaliated = true
            end)

            Phases._action_move("mover", { 6, 1, 0 })
            assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ retaliate = true }) -- S52 CA-26: take the offered hit

            Combat.roll_die = orig_roll
            Combat.apply_damage = orig_apply

            assert.is_true(retaliated, "moving out of an engaged pair must trigger retaliation")
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        -- ================================================================
        -- Regression: 2026-05-22 freeze. When move-while-engaged retaliation
        -- KILLED the mover, Combat.process_defeat cleared current_activation
        -- before the inner retaliation callback ran, so the callback's
        -- `local owner = act and ...` resolved to nil and the handoff to
        -- _action_after_activation was silently skipped. Result: no next
        -- player prompt, HUD stuck on the retaliation roll. Fix captures
        -- moving_owner before retaliation runs.
        -- ================================================================
        it("move-kill-by-retaliation still hands off to the next player", function()
            -- Mover with 1 HP — any hit kills.
            make_unit("mover", "player1", {
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 10, def = 10, hp = 1 },
                health = 1,
                max_health = 1,
            })
            -- Adjacent engager (player2). Off the move's straight-line path.
            make_unit("engager", "player2", {
                position = { 0, 1, 2 },
                stats = { acc = 2, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
                health = 10,
                max_health = 10,
            })
            -- Second player2 unit so _prompt_activate(player2) finds an
            -- activatable unit and sets a new pending_decision.
            make_unit("p2_other", "player2", {
                position = { 10, 1, 10 },
                stats = { acc = 0, pow = "1/0", rng = 0, spd = 4, def = 10, hp = 10 },
                health = 10,
                max_health = 10,
            })

            State.initiative = "player1"
            Actions.begin_activation("mover")

            -- Force retaliation to kill the mover. Real Combat.apply_damage
            -- depends on HudCompat which isn't wired in headless specs, so
            -- mock it to drop HP and call the on_complete callback.
            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_pk, cb)
                cb(20)
            end
            local orig_apply = Combat.apply_damage
            Combat.apply_damage = function(target_id, amount, _ctx, on_complete)
                local u = State.units[target_id]
                if u then
                    u.health = math.max(0, u.health - amount)
                end
                if on_complete then
                    on_complete()
                end
            end

            Phases._action_move("mover", { 6, 1, 0 })
            assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ retaliate = true }) -- S52 CA-26: take the offered hit

            Combat.roll_die = orig_roll
            Combat.apply_damage = orig_apply

            -- Mover must be removed.
            assert.is_nil(State.units["mover"], "mover should be defeated by retaliation")
            -- current_activation must be cleared.
            assert.is_nil(State.current_activation, "activation must end after the kill")
            -- The handoff must have set up the next-player activate prompt
            -- (this is the assertion that catches the freeze regression).
            assert.is_not_nil(State.pending_decision, "handoff must set a new pending_decision")
            assert.are.equal(
                "action_select_unit",
                State.pending_decision.type,
                "next pending_decision should be the activate prompt"
            )
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "next activator should be the opponent (player2)"
            )
        end)

        -- ================================================================
        -- Regression: 2026-05-26 live walk. Free-hit Knockback (Horned
        -- Helmet on the retaliator) prompted and resolved, but the mover
        -- was still teleported to its original drag destination — the
        -- after_retaliation tail in _action_move blindly overwrote the
        -- push position with the planned dest. Fix detects a forced-move
        -- during retaliation and lets the move end at the push position.
        -- ================================================================
        it("free-hit Knockback interrupts the move at the push position", function()
            -- This file's before_each doesn't reset EffectRegistry, so the
            -- generic Knockback subscriber isn't auto-wired. Reset + the
            -- registration is what _register_knockback_generic does
            -- automatically at engine start; do it here so the spec
            -- exercises the same Events handler the runtime uses.
            EffectRegistry.reset()
            make_unit("mover", "player1", {
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 10, def = 10, hp = 20 },
                health = 20,
                max_health = 20,
            })
            -- Engager 2" off-axis at z=2: rim-to-rim (0.75+0.75) keeps
            -- this inside the 1" engagement range, but the move path
            -- along z=0 stays clear so validate_move accepts (6, 0).
            make_unit("engager", "player2", {
                position = { 0, 1, 2 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
                health = 10,
                max_health = 10,
            })
            EffectRegistry.equip_attachment("engager", "Horned Helmet") -- Knockback 4

            State.initiative = "player1"
            Actions.begin_activation("mover")

            -- Force a free-hit roll, mock damage application.
            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_pk, cb)
                cb(15)
            end
            local orig_apply = Combat.apply_damage
            Combat.apply_damage = function(target_id, amount, _ctx, on_complete)
                local u = State.units[target_id]
                if u then
                    u.health = math.max(0, u.health - amount)
                end
                if on_complete then
                    on_complete()
                end
            end

            -- Auto-resolve the Knockback prompt by picking the full 4".
            State._decision_auto_resolver = function(d)
                if d.type == "knockback_decision" then
                    return 4
                end
                return nil
            end

            Phases._action_move("mover", { 6, 1, 0 })

            Combat.roll_die = orig_roll
            Combat.apply_damage = orig_apply
            State._decision_auto_resolver = nil

            -- Mover at (0,0,0), engager at (0,0,2). Push direction is
            -- straight away from engager → toward -z. 4" push from
            -- (0,0,0) ends near (0,0,-4). Planned dest was (6,0) — must
            -- NOT be applied (mover interrupted at push position).
            local pos = State.units["mover"].position
            local x = pos.x or pos[1]
            local z = pos.z or pos[3]
            assert.is_true(z < -3.5 and z > -4.5, 'expected mover pushed ~4" along -z, got z=' .. tostring(z))
            assert.is_true(math.abs(x - 6) > 1, "expected mover NOT at planned dest x=6, got x=" .. tostring(x))

            if State.current_activation then
                Actions.end_activation()
            end
        end)

        -- 2026-08-03 second re-audit Item 2: MEASURED consequence of the
        -- previous sweep's wrong exclusion ("Knockback uses
        -- UI_Decision.show_knockback_prompt directly, not
        -- set_pending_decision" -- factually wrong: it IS set_pending_
        -- decision underneath). A Knockback prompt that fails to render
        -- during a free-hit retaliation must not stall
        -- Combat.resolve_retaliation's on_attack_hit_pre_damage drain
        -- forever -- on_refused must resolve with distance 0 so the drain
        -- advances to Combat.apply_damage.
        it(
            "a Knockback prompt that fails to render during a free-hit retaliation still lets damage apply "
                .. "(on_refused resolves distance 0, advancing the stalled drain)",
            function()
                EffectRegistry.reset()
                make_unit("ret", "player2", {
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
                    health = 10,
                    max_health = 10,
                })
                make_unit("target", "player1", {
                    position = { 1, 1, 0 },
                    stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 20 },
                    health = 20,
                    max_health = 20,
                })
                EffectRegistry.equip_attachment("ret", "Horned Helmet") -- Knockback 4

                local orig_roll = Combat.roll_die
                Combat.roll_die = function(_pk, cb)
                    cb(15) -- guarantees a hit (acc 5 + Horned Helmet vs def 10)
                end
                local orig_apply = Combat.apply_damage
                Combat.apply_damage = function(target_id, amount, _ctx, on_complete)
                    local u = State.units[target_id]
                    if u then
                        u.health = math.max(0, u.health - amount)
                    end
                    if on_complete then
                        on_complete()
                    end
                end

                -- Simulate a render failure for the knockback prompt --
                -- mirrors main.lua's wired hook throwing in live TTS (e.g. a
                -- stale-userdata access).
                State._on_pending_decision = function(d)
                    if d.type == "knockback_decision" then
                        error("simulated HUD render failure")
                    end
                end

                local completed_count = 0
                Combat.resolve_retaliation("ret", "target", function()
                    completed_count = completed_count + 1
                end, "free_hit")
                assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
                State.resolve_decision({ retaliate = true }) -- S52 CA-26: take the offered hit

                Combat.roll_die = orig_roll
                Combat.apply_damage = orig_apply
                State._on_pending_decision = nil

                assert.are.equal(
                    1,
                    completed_count,
                    "resolve_retaliation's callback must fire EXACTLY once (not 0 = stalled, not 2 = double-applied)"
                )
                assert.is_true(
                    State.units["target"].health < 20,
                    "damage must still apply even though the Knockback prompt failed to render"
                )
                local pos = State.units["target"].position
                local x = pos.x or pos[1]
                assert.are.equal(1, x, 'target must NOT have been pushed -- a refused Knockback applies 0" push')
            end
        )
    end)

    -- ============================================================
    -- Attack flow
    -- ============================================================

    describe("Attack flow", function()
        it("attack calls perform_attack and re-prompts", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            make_unit("e1", "player2", { position = { 1, 1, 0 } })
            Actions.begin_activation("u1")

            -- Override die roll for deterministic test
            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_pk, cb)
                cb(10)
            end

            -- Mock melee validation
            local orig_melee = Combat.validate_melee_attack
            Combat.validate_melee_attack = function()
                return { valid = true }
            end

            -- Stub combat resolution to avoid deep dependencies
            local orig_resolve = Combat.resolve_attack
            Combat.resolve_attack = function()
                return { die_value = 10, result_type = "hit", damage = 3, valid = true }
            end
            local orig_apply = Combat.apply_damage
            Combat.apply_damage = function(_t, _a, _c, on_complete)
                if on_complete then
                    on_complete()
                end
            end
            local orig_defeat = Combat.check_defeat
            Combat.check_defeat = function()
                return false
            end

            -- Stub engagement
            local orig_ret = Engagement.check_retaliation
            Engagement.check_retaliation = function()
                return { retaliators = {}, has_retaliators = false }
            end

            local decisions = capture_decisions()
            Phases._action_attack("u1", "e1", "melee")

            -- Should re-prompt after attack
            local found = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    found = true
                end
            end
            assert.is_true(found)

            Combat.roll_die = orig_roll
            Combat.validate_melee_attack = orig_melee
            Combat.resolve_attack = orig_resolve
            Combat.apply_damage = orig_apply
            Combat.check_defeat = orig_defeat
            Engagement.check_retaliation = orig_ret
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        it("invalid attack prints error and re-prompts", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2", { position = { 100, 1, 100 } })
            Actions.begin_activation("u1")

            -- Mock validation to fail
            local orig_melee = Combat.validate_melee_attack
            Combat.validate_melee_attack = function()
                return { valid = false, reason = "out of range" }
            end
            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_pk, cb)
                cb(10)
            end

            capture_decisions()
            Phases._action_attack("u1", "e1", "melee")

            assert.spy(_G.printToAll).was.called()

            Combat.validate_melee_attack = orig_melee
            Combat.roll_die = orig_roll
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        it("_get_valid_attack_targets finds enemies in range", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            make_unit("e1", "player2", { position = { 1, 1, 0 } })
            make_unit("a1", "player1", { position = { 2, 1, 0 } })

            local orig_melee = Combat.validate_melee_attack
            Combat.validate_melee_attack = function(attacker, target)
                if attacker == "u1" and target == "e1" then
                    return { valid = true }
                end
                return { valid = false }
            end
            local orig_ranged = Combat.validate_ranged_attack
            Combat.validate_ranged_attack = function()
                return { valid = false }
            end

            local targets = Phases._get_valid_attack_targets("u1")
            assert.are.equal(1, #targets)
            assert.are.equal("e1", targets[1].unit_id)

            Combat.validate_melee_attack = orig_melee
            Combat.validate_ranged_attack = orig_ranged
        end)

        it("_get_valid_attack_targets returns empty for no enemies", function()
            make_unit("u1", "player1")
            local orig_melee = Combat.validate_melee_attack
            Combat.validate_melee_attack = function()
                return { valid = false }
            end
            local orig_ranged = Combat.validate_ranged_attack
            Combat.validate_ranged_attack = function()
                return { valid = false }
            end

            local targets = Phases._get_valid_attack_targets("u1")
            assert.are.equal(0, #targets)

            Combat.validate_melee_attack = orig_melee
            Combat.validate_ranged_attack = orig_ranged
        end)

        -- 2026-08-03 second re-audit Item 2: Pull is the second raiser found
        -- by the proper sweep -- same defer-pattern shape as Knockback, but
        -- registered on actions.lua's on_attack_resolved drain instead of
        -- on_attack_hit_pre_damage. A prompt that fails to render must not
        -- stall the attack drain forever -- on_refused must resolve with
        -- distance 0 so the caller's callback (and the re-prompt) still run.
        it(
            "a Pull prompt that fails to render still lets the attack drain complete and re-prompt "
                .. "(on_refused resolves distance 0)",
            function()
                EffectRegistry.reset()
                make_unit("u1", "player1", { position = { 0, 1, 0 } })
                make_unit("e1", "player2", { position = { 5, 1, 0 } })
                State.units["u1"].skills = { "Pull" }
                EffectRegistry.register_unit_skills("u1")
                Actions.begin_activation("u1")

                local orig_roll = Combat.roll_die
                Combat.roll_die = function(_pk, cb)
                    cb(10)
                end
                local orig_ranged = Combat.validate_ranged_attack
                Combat.validate_ranged_attack = function()
                    return { valid = true }
                end
                local orig_resolve = Combat.resolve_attack
                Combat.resolve_attack = function()
                    return { die_value = 10, result_type = "hit", damage = 3, valid = true }
                end
                local orig_apply = Combat.apply_damage
                Combat.apply_damage = function(_t, _a, _c, on_complete)
                    if on_complete then
                        on_complete()
                    end
                end
                local orig_defeat = Combat.check_defeat
                Combat.check_defeat = function()
                    return false
                end
                local orig_ret = Engagement.check_retaliation
                Engagement.check_retaliation = function()
                    return { retaliators = {}, has_retaliators = false }
                end

                -- Simulate a render failure for the Pull prompt specifically;
                -- every other decision (e.g. the trailing action_choose_action
                -- re-prompt) renders normally. Count re-prompts to also prove
                -- the drain advances EXACTLY once (not 0 = stalled, not 2+ =
                -- double-advanced).
                local reprompt_count = 0
                State._on_pending_decision = function(d)
                    if d.type == "pull_decision" then
                        error("simulated HUD render failure")
                    end
                    if d.type == "action_choose_action" then
                        reprompt_count = reprompt_count + 1
                    end
                    UI_Decision.show(d)
                end

                Phases._action_attack("u1", "e1", "ranged")

                Combat.roll_die = orig_roll
                Combat.validate_ranged_attack = orig_ranged
                Combat.resolve_attack = orig_resolve
                Combat.apply_damage = orig_apply
                Combat.check_defeat = orig_defeat
                Engagement.check_retaliation = orig_ret
                State._on_pending_decision = nil

                assert.is_not_nil(State.pending_decision, "the attack drain must complete and re-prompt, not stall")
                assert.are.equal("action_choose_action", State.pending_decision.type)
                assert.are.equal(
                    1,
                    reprompt_count,
                    "the drain must advance to the re-prompt EXACTLY once (not 0 = stalled, not 2+ = double-advanced)"
                )

                if State.current_activation then
                    Actions.end_activation()
                end
            end
        )
    end)

    -- ============================================================
    -- Spell flow
    -- ============================================================

    describe("Spell flow", function()
        -- S29: this test used to replace Spells.DEFINITIONS WHOLESALE with a
        -- fabricated ["Test Blast"] = { effect = "self_buff" } matching no
        -- CARD_DB card -- and `self_buff` is not a resolver anywhere in the
        -- repo. Because the def was invented, the test asserted that a
        -- filter-less def SHOULD cast with no targets, which is the exact
        -- shape of the answer-composition defect S29 exists to fix: 46 of the
        -- 75 real defs carry no target_filter, and most of them DO consume
        -- targets, so they are charged full price and silently do nothing.
        -- Pinning that as correct against a card nobody can hold made the
        -- suite defend the bug.
        --
        -- Rewritten against Death's Call, which is the ONLY resolver in
        -- effects/spells.lua whose targets parameter is underscore-prefixed as
        -- deliberately unused (`function(def, _targets, player_key, ...)`,
        -- spells.lua:1842, with the comment at :1851 saying so). It is a real
        -- channel (echo 5, spells.lua:418-422) that enumerates its own victims
        -- from State.units, so "needs no target picker" is TRUE of it rather
        -- than merely asserted. If anyone later gives a genuinely global spell
        -- a target_filter, this now goes red instead of staying green.
        it("a spell that genuinely needs no targets skips the picker and casts", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            State.players.player1.echo = 10
            -- S31 finding 1 (the _action_spell pre-check). The echo was already
            -- seeded here; the HAND never was, so this seat did not legally hold
            -- Death's Call and `Spells.can_play_spell` refuses the cast with
            -- "card not in hand". It passed only because _action_spell used to
            -- reach play_spell without consulting can_play_spell first -- i.e.
            -- it was measuring the picker branch for a cast no seat could make.
            -- ⚠️ The fixture was wrong, not the rule. Do not restore the old
            -- order to make this green (rule fenced in spec/s31_closeout_spec.lua).
            State.players.player1.hand = { "Death's Call" }

            -- Guard the premise rather than assuming it: if Death's Call ever
            -- gains a target_filter this test is measuring the wrong branch.
            local def = Spells.DEFINITIONS["Death's Call"]
            assert.is_not_nil(def, "Death's Call must exist in Spells.DEFINITIONS")
            assert.is_nil(def.target_filter, "Death's Call must remain filter-less for this test to mean anything")
            assert.is_not_nil(CARD_DB["Death's Call"], "the def under test must correspond to a real card")

            local orig_play = Spells.play_spell
            local played, seen_targets = false, nil
            -- Honour the CPS contract so the on_spell_done tail runs too,
            -- instead of stopping at the branch (phases.lua:1981-2008).
            Spells.play_spell = function(_pk, _card, targets, cb)
                played = true
                seen_targets = targets
                if cb then
                    cb({ valid = true })
                end
                return { valid = true }
            end

            Phases._action_spell("player1", "Death's Call", nil)

            Spells.play_spell = orig_play
            assert.is_true(played, "a filter-less spell must reach play_spell, not the target picker")
            assert.is_nil(
                State.pending_decision and State.pending_decision.type == "action_select_spell_target" or nil,
                "no spell-target picker may be raised for a spell that takes no targets"
            )
            assert.is_nil(seen_targets, "the drag path composes no targets field at all (main.lua:729)")

            if State.current_activation then
                Actions.end_activation()
            end
        end)

        it("targeted spell prompts for targets when none provided", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2")
            Actions.begin_activation("u1")
            -- S31 finding 1 (the _action_spell pre-check): same fixture defect
            -- as the sibling above, one worse -- neither the hand NOR the echo
            -- was seeded, so this cast was doubly illegal and the picker it
            -- asserts could never have been reached from a seat.
            State.players.player1.echo = 10
            State.players.player1.hand = { "Twin Flames" }

            local decisions = capture_decisions()
            Phases._action_spell("player1", "Twin Flames", nil)

            local found = false
            for _, d in ipairs(decisions) do
                if d.type == "action_select_spell_target" then
                    found = true
                end
            end
            assert.is_true(found)

            Actions.end_activation()
        end)

        it("cancel spell target returns to action prompt", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2")
            Actions.begin_activation("u1")

            local decisions = capture_decisions()
            Phases._prompt_spell_target("player1", "Twin Flames", Spells.DEFINITIONS["Twin Flames"])

            -- Find the spell target decision and resolve with cancel
            for _, d in ipairs(decisions) do
                if d.type == "action_select_spell_target" then
                    d.callback("cancel")
                    break
                end
            end

            -- Should have re-prompted with action_choose_action
            local found = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    found = true
                end
            end
            assert.is_true(found)

            Actions.end_activation()
        end)

        it("Phase 2H-49: casting a channel raises swift_reaction when responder has a counter", function()
            -- Regression for the 2H-49 live-test bug: phases._action_spell
            -- was sync, so even though SpellsSwift.check_timing_window
            -- supports CPS, the action-phase entry never passed a callback.
            -- The §52 guard then collapsed the counter window before any
            -- decision could surface in live. This test exercises the
            -- entry-point end-to-end: P2 casts a channel, P1 holds a
            -- channel-filtered counter, the engine MUST raise a
            -- swift_reaction decision targeted at player1, and the post-
            -- spell continuation MUST NOT fire until the decision resolves.
            make_unit("u_p2", "player2", { card_name = "u_p2" })
            make_unit("a_p2", "player2", { card_name = "a_p2" })
            Actions.begin_activation("u_p2")
            State.players.player2.echo = 10
            State.players.player1.echo = 10
            -- P1 holds a channel-filtered counter (Neutralizing Ward, cost 3).
            State.players.player1.hand = { "Neutralizing Ward" }
            -- P2 has Liastrum Stride (channel, target_filter = "allies").
            State.players.player2.hand = { "Liastrum Stride" }

            local decisions = capture_decisions()
            -- Track that the action_choose_action re-prompt does NOT fire
            -- before the swift_reaction decision is resolved.
            local choose_count_before_resolve = 0
            local swift_seen = false
            local swift_decision

            State._on_pending_decision = function(d)
                table.insert(decisions, d)
                if d.type == "swift_reaction" then
                    swift_seen = true
                    swift_decision = d
                elseif d.type == "action_choose_action" and not swift_seen then
                    choose_count_before_resolve = choose_count_before_resolve + 1
                end
            end

            Phases._action_spell("player2", "Liastrum Stride", { "a_p2" })

            assert.is_true(swift_seen, "swift_reaction decision should have been raised")
            assert.is_not_nil(swift_decision)
            assert.are.equal("player1", swift_decision.player_key)
            assert.are.equal("spell_play", swift_decision.context.window_type)
            local available = swift_decision.context.available_swifts
            assert.is_not_nil(available)
            local has_neutralizing = false
            for _, name in ipairs(available) do
                if name == "Neutralizing Ward" then
                    has_neutralizing = true
                end
            end
            assert.is_true(has_neutralizing, "Neutralizing Ward should be in available_swifts")
            -- Suspension assertion: the action_choose_action re-prompt MUST
            -- NOT have fired before the swift_reaction decision resolves.
            -- (choose_count_before_resolve counts only re-prompts that
            -- happened with no swift_reaction in flight.)
            assert.are.equal(0, choose_count_before_resolve)

            -- Drain the swift_reaction with Pass — the channel resolves
            -- normally. Liastrum Stride grants the ally a free move, which the
            -- Phase 2H-51 drain surfaces BEFORE the active unit's re-prompt.
            swift_decision.callback(nil)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_move", State.pending_decision.type)
            -- Decline the granted move; the drain then hands back to the
            -- active unit and the action_choose_action re-prompt fires.
            State.resolve_decision("decline")
            local choose_fired = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    choose_fired = true
                end
            end
            assert.is_true(
                choose_fired,
                "post-spell action_choose_action re-prompt should fire after Pass + granted-move decline"
            )

            Actions.end_activation()
        end)

        it("_get_valid_spell_targets filters enemies correctly", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2")
            make_unit("a1", "player1")

            local targets = Phases._get_valid_spell_targets("player1", { target_filter = "enemies" })
            assert.are.equal(1, #targets)
            assert.are.equal("e1", targets[1].unit_id)
        end)

        it("_get_valid_spell_targets filters allies correctly", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2")
            make_unit("a1", "player1")

            local targets = Phases._get_valid_spell_targets("player1", { target_filter = "allies" })
            assert.are.equal(2, #targets) -- u1 and a1
        end)

        it("_get_valid_spell_targets any_unit returns all", function()
            make_unit("u1", "player1")
            make_unit("e1", "player2")

            local targets = Phases._get_valid_spell_targets("player1", { target_filter = "any_unit" })
            assert.are.equal(2, #targets)
        end)

        it("no valid targets prints message and re-prompts", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")
            -- No enemies exist

            local decisions = capture_decisions()
            Phases._prompt_spell_target("player1", "Twin Flames", { target_filter = "enemies", max_targets = 2 })

            assert.spy(_G.printToAll).was.called()

            -- Should re-prompt
            local found = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    found = true
                end
            end
            assert.is_true(found)

            Actions.end_activation()
        end)

        -- =========================================================
        -- Task 6 review finding 3 (2026-08-05): both _get_valid_spell_targets
        -- and Bridge.show_spell_target_buttons ran bare, BEFORE
        -- State.set_pending_decision -- the same shape
        -- _run_granted_ap_action's step() was hardened against in the
        -- previous round (phases_spec.lua's "still raises
        -- action_granted_ap_choose ... faults" specs). Liastrum Transmuter
        -- reaches this picker as a continuation under the on_unit_defeated
        -- advance-on-failure drain (its own on_refused is exactly how it
        -- wires its chain-back) -- a fault in either call used to skip
        -- set_pending_decision entirely, and since _prompt_spell_target
        -- itself is called synchronously from inside a decision callback
        -- (never pcall-wrapped by its own caller), the fault would
        -- propagate as an uncaught throw right out of that callback.
        -- =========================================================

        it(
            "falls back to on_cancel (a valid terminal), without throwing, when "
                .. "_get_valid_spell_targets faults before set_pending_decision",
            function()
                make_unit("u1", "player1")
                make_unit("e1", "player2")
                Actions.begin_activation("u1")

                local saved_targets_fn = Phases._get_valid_spell_targets
                Phases._get_valid_spell_targets = function()
                    error("simulated fault touching live TTS state")
                end

                local decisions = capture_decisions()
                local cancel_calls = 0
                -- Restore the stub BEFORE asserting: if the call under test
                -- throws (the exact regression), an assertion failure here
                -- must not leave Phases._get_valid_spell_targets permanently
                -- broken for every later test in this file.
                local ok = pcall(function()
                    Phases._prompt_spell_target("player1", "Twin Flames", Spells.DEFINITIONS["Twin Flames"], {
                        on_targets = function() end,
                        on_cancel = function()
                            cancel_calls = cancel_calls + 1
                        end,
                    })
                end)

                Phases._get_valid_spell_targets = saved_targets_fn

                assert.is_true(ok, "a fault in _get_valid_spell_targets must not throw out of _prompt_spell_target")
                assert.are.equal(
                    1,
                    cancel_calls,
                    "on_cancel is this picker's terminal for 'no targets' -- a fault must reach it exactly "
                        .. "once, not throw or silently drop the caller"
                )
                local raised = false
                for _, d in ipairs(decisions) do
                    if d.type == "action_select_spell_target" then
                        raised = true
                    end
                end
                assert.is_false(raised, "no valid targets could be computed -- no decision should be raised")

                Actions.end_activation()
            end
        )

        it(
            "still raises action_select_spell_target, without throwing, when "
                .. "Bridge.show_spell_target_buttons faults before set_pending_decision",
            function()
                make_unit("u1", "player1")
                make_unit("e1", "player2")
                Actions.begin_activation("u1")

                local saved_fn = Bridge.show_spell_target_buttons
                Bridge.show_spell_target_buttons = function()
                    error("simulated Bridge fault")
                end

                local decisions = capture_decisions()
                local ok = pcall(function()
                    Phases._prompt_spell_target("player1", "Twin Flames", Spells.DEFINITIONS["Twin Flames"])
                end)

                Bridge.show_spell_target_buttons = saved_fn

                assert.is_true(ok, "a Bridge fault here must not throw out of _prompt_spell_target")
                local raised = false
                for _, d in ipairs(decisions) do
                    if d.type == "action_select_spell_target" then
                        raised = true
                    end
                end
                assert.is_true(raised, "the decision must still be raised despite the Bridge fault")

                Actions.end_activation()
            end
        )

        -- Task B3 piece 4: _prompt_spell_target(pk, card_name, def, opts) lets a
        -- caller other than the normal spell-cast flow drive the SAME picker
        -- (e.g. a future swift-spell path that has no target picker today).
        describe("opts.on_targets / opts.on_cancel (Task B3 piece 4)", function()
            it("routes a target choice through opts.on_targets instead of Phases._action_spell", function()
                make_unit("u1", "player1")
                make_unit("e1", "player2")
                Actions.begin_activation("u1")

                local spell_cast = false
                local orig_action_spell = Phases._action_spell
                Phases._action_spell = function()
                    spell_cast = true
                end

                local got_targets
                local decisions = capture_decisions()
                Phases._prompt_spell_target("player1", "Twin Flames", Spells.DEFINITIONS["Twin Flames"], {
                    on_targets = function(targets)
                        got_targets = targets
                    end,
                    on_cancel = function() end,
                })

                for _, d in ipairs(decisions) do
                    if d.type == "action_select_spell_target" then
                        d.callback({ targets = { "e1" } })
                        break
                    end
                end

                assert.are.same({ "e1" }, got_targets)
                assert.is_false(spell_cast, "the default spell-cast flow must not fire when on_targets is given")

                Phases._action_spell = orig_action_spell
                Actions.end_activation()
            end)

            it("normalizes a single target_id choice into a one-element array for on_targets", function()
                make_unit("u1", "player1")
                make_unit("e1", "player2")
                Actions.begin_activation("u1")

                local got_targets
                local decisions = capture_decisions()
                Phases._prompt_spell_target("player1", "Twin Flames", Spells.DEFINITIONS["Twin Flames"], {
                    on_targets = function(targets)
                        got_targets = targets
                    end,
                })

                for _, d in ipairs(decisions) do
                    if d.type == "action_select_spell_target" then
                        d.callback({ target_id = "e1" })
                        break
                    end
                end

                assert.are.same({ "e1" }, got_targets)

                Actions.end_activation()
            end)

            it(
                "routes an explicit cancel through opts.on_cancel instead of re-prompting action_choose_action",
                function()
                    make_unit("u1", "player1")
                    make_unit("e1", "player2")
                    Actions.begin_activation("u1")

                    local cancelled = false
                    local decisions = capture_decisions()
                    Phases._prompt_spell_target("player1", "Twin Flames", Spells.DEFINITIONS["Twin Flames"], {
                        on_targets = function() end,
                        on_cancel = function()
                            cancelled = true
                        end,
                    })

                    for _, d in ipairs(decisions) do
                        if d.type == "action_select_spell_target" then
                            d.callback("cancel")
                            break
                        end
                    end

                    assert.is_true(cancelled)
                    for _, d in ipairs(decisions) do
                        assert.are_not.equal("action_choose_action", d.type)
                    end

                    Actions.end_activation()
                end
            )

            it("routes the no-valid-targets short-circuit through opts.on_cancel", function()
                make_unit("u1", "player1")
                -- No enemies exist.
                Actions.begin_activation("u1")

                local cancelled = false
                local decisions = capture_decisions()
                Phases._prompt_spell_target("player1", "Twin Flames", { target_filter = "enemies", max_targets = 2 }, {
                    on_targets = function() end,
                    on_cancel = function()
                        cancelled = true
                    end,
                })

                assert.spy(_G.printToAll).was.called()
                assert.is_true(cancelled)
                for _, d in ipairs(decisions) do
                    assert.are_not.equal("action_choose_action", d.type)
                end

                Actions.end_activation()
            end)

            -- Review-fix regression (minor): the callback's if/elseif chain
            -- previously handled only "cancel", {targets=...} and
            -- {target_id=...} -- any other choice shape called NEITHER
            -- callback, silently dropping the continuation. Harmless for the
            -- old hard-coded Phases._prompt_action() default, but now that a
            -- foreign caller supplies its own on_cancel, a dropped
            -- continuation means that caller's flow never resumes.
            it(
                "routes an unrecognized choice shape through opts.on_cancel instead of dropping "
                    .. "the continuation (Task B3 review fix)",
                function()
                    make_unit("u1", "player1")
                    make_unit("e1", "player2")
                    Actions.begin_activation("u1")

                    local cancelled = false
                    local targeted = false
                    local decisions = capture_decisions()
                    Phases._prompt_spell_target("player1", "Twin Flames", Spells.DEFINITIONS["Twin Flames"], {
                        on_targets = function()
                            targeted = true
                        end,
                        on_cancel = function()
                            cancelled = true
                        end,
                    })

                    for _, d in ipairs(decisions) do
                        if d.type == "action_select_spell_target" then
                            -- Neither "cancel", nor {targets=...}, nor
                            -- {target_id=...} -- unrecognized by the chain.
                            d.callback({})
                            break
                        end
                    end

                    assert.is_true(cancelled, "an unrecognized choice shape must still land on exactly one callback")
                    assert.is_false(targeted)

                    Actions.end_activation()
                end
            )
        end)
    end)

    -- ============================================================
    -- Shift flow
    -- ============================================================

    describe("Shift flow", function()
        it("valid shift spends 2 AP and moves", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            Actions.begin_activation("u1")

            local orig_validate = Movement.validate_shift
            Movement.validate_shift = function()
                return { valid = true }
            end

            local initial_ap = State.current_activation.ap
            Phases._action_shift("u1", { 3, 1, 0 })

            assert.are.equal(initial_ap - Config.AP_COST_SHIFT, State.current_activation.ap)
            assert.are.same({ 3, 1, 0 }, State.units.u1.position)
            -- Mode should be reset
            assert.is_nil(Phases._action_mode)

            Movement.validate_shift = orig_validate
            Actions.end_activation()
        end)

        it("invalid shift re-prompts", function()
            make_unit("u1", "player1")
            Actions.begin_activation("u1")

            local orig_validate = Movement.validate_shift
            Movement.validate_shift = function()
                return { valid = false, reason = "blocked" }
            end

            local decisions = capture_decisions()
            Phases._action_shift("u1", { 10, 1, 10 })

            local found = false
            for _, d in ipairs(decisions) do
                if d.type == "action_choose_action" then
                    found = true
                end
            end
            assert.is_true(found)

            Movement.validate_shift = orig_validate
            Actions.end_activation()
        end)
    end)

    -- ============================================================
    -- Charge DRAG flow (destination-based, Phase 2H-15)
    -- Standee drop within 2xSPD with Phases._action_mode == "charge".
    -- Target is resolved by adjacency to the drop point: 1 candidate
    -- auto-resolves, 0 rejects with snap-back, 2+ prompts a pick.
    -- ============================================================

    describe("Charge drag flow", function()
        local default_stats = { acc = 3, pow = "3/1", rng = 0, spd = 8, def = 3, hp = 5 }

        before_each(function()
            -- Stub overlay rendering (TTS API) so charge-drag doesn't fault.
            Bridge.hide_movement_range = Bridge.hide_movement_range or function() end
        end)

        it("_action_execute routes charge with destination to drag handler", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 }, stats = default_stats })
            Actions.begin_activation("u1")

            local captured_uid, captured_dest
            local orig_drag = Phases._action_charge_drag
            Phases._action_charge_drag = function(uid, dest)
                captured_uid = uid
                captured_dest = dest
            end

            Phases._action_execute({ action = "charge", destination = { 10, 1, 0 } })

            assert.are.equal("u1", captured_uid)
            assert.are.same({ 10, 1, 0 }, captured_dest)

            Phases._action_charge_drag = orig_drag
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        it("auto-targets the sole adjacent enemy and runs charge", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 }, stats = default_stats })
            -- Enemy at (12, 0): drop at (10, 0) lands 2" center → rim 0.5" (within 1").
            make_unit("e1", "player2", { position = { 12, 1, 0 }, stats = default_stats })
            Actions.begin_activation("u1")

            local exec_uid, exec_target, exec_dest
            local orig_exec = Phases._action_charge_execute
            Phases._action_charge_execute = function(uid, target_id, dest)
                exec_uid = uid
                exec_target = target_id
                exec_dest = dest
            end

            Phases._action_charge_drag("u1", { 10, 1, 0 })

            assert.are.equal("u1", exec_uid)
            assert.are.equal("e1", exec_target)
            assert.are.same({ 10, 1, 0 }, exec_dest)

            Phases._action_charge_execute = orig_exec
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        it("rejects and snaps back when no enemy is adjacent to drop point", function()
            make_unit("u1", "player1", { guid = "snap_guid", position = { 0, 1, 0 }, stats = default_stats })
            make_unit("e1", "player2", { position = { 20, 1, 0 }, stats = default_stats })
            Actions.begin_activation("u1")

            local snapped_back = false
            local snap_mock = _tts_mock.make_object({ guid = "snap_guid" })
            snap_mock.setPositionSmooth = function()
                snapped_back = true
            end
            _G.getObjectFromGUID = function(guid)
                if guid == "snap_guid" then
                    return snap_mock
                end
                return nil
            end

            local exec_called = false
            local orig_exec = Phases._action_charge_execute
            Phases._action_charge_execute = function()
                exec_called = true
            end

            local ap_before = State.current_activation.ap
            Phases._action_charge_drag("u1", { 10, 1, 0 })

            assert.is_false(exec_called)
            assert.are.equal(ap_before, State.current_activation.ap)
            assert.spy(_G.printToAll).was.called()
            -- Standee snaps back to origin
            assert.is_true(snapped_back)

            Phases._action_charge_execute = orig_exec
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        it("prompts target pick when multiple enemies are adjacent", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 }, stats = default_stats })
            -- Two enemies side by side ahead of the drop point (10,1,0), both
            -- within 1" rim and both on the traced line of sight. (S237 round 2:
            -- the pick offers only enemies whose landing the door accepts -- e2
            -- used to sit at 8.5, in the lane, and is no longer offered.)
            make_unit("e1", "player2", { position = { 11.2, 1, 0.6 }, stats = default_stats })
            make_unit("e2", "player2", { position = { 11.2, 1, -0.6 }, stats = default_stats })
            Actions.begin_activation("u1")

            local exec_called = false
            local orig_exec = Phases._action_charge_execute
            Phases._action_charge_execute = function()
                exec_called = true
            end

            local decisions = capture_decisions()
            Phases._action_charge_drag("u1", { 10, 1, 0 })

            -- Does not resolve yet — waits for pick.
            assert.is_false(exec_called)
            local found_pick = false
            for _, d in ipairs(decisions) do
                if d.type == "action_charge_pick_target" then
                    found_pick = true
                    assert.are.same(
                        { "e1", "e2" },
                        (function()
                            local list = {}
                            for _, cid in ipairs(d.context.candidates) do
                                table.insert(list, cid)
                            end
                            table.sort(list)
                            return list
                        end)()
                    )
                end
            end
            assert.is_true(found_pick, "expected action_charge_pick_target decision")

            Phases._action_charge_execute = orig_exec
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        it("clamps a small overshoot beyond 2xSPD onto the 2xSPD circle", function()
            local stats = { acc = 3, pow = "3/1", rng = 0, spd = 6, def = 3, hp = 5 }
            make_unit("u1", "player1", { position = { 0, 1, 0 }, stats = stats })
            -- Enemy such that clamped drop (12,0) lands adjacent.
            make_unit("e1", "player2", { position = { 14, 1, 0 }, stats = stats })
            Actions.begin_activation("u1")

            local exec_dest
            local orig_exec = Phases._action_charge_execute
            Phases._action_charge_execute = function(_uid, _tid, dest)
                exec_dest = dest
            end

            -- 12.3" > 12" (2*6) but within 0.5" clamp tolerance.
            Phases._action_charge_drag("u1", { 12.3, 1, 0 })

            assert.is_truthy(exec_dest, "charge should execute after clamp")
            -- Clamped to exactly 12 along the +x vector.
            assert.is_true(math.abs(exec_dest[1] - 12) < 0.01)
            assert.is_true(math.abs(exec_dest[3]) < 0.01)

            Phases._action_charge_execute = orig_exec
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        it("rejects overshoot beyond clamp tolerance", function()
            local stats = { acc = 3, pow = "3/1", rng = 0, spd = 6, def = 3, hp = 5 }
            make_unit("u1", "player1", { guid = "over_guid", position = { 0, 1, 0 }, stats = stats })
            make_unit("e1", "player2", { position = { 20, 1, 0 }, stats = stats })
            Actions.begin_activation("u1")

            _G.getObjectFromGUID = function(guid)
                if guid == "over_guid" then
                    return _tts_mock.make_object({
                        guid = "over_guid",
                        setPositionSmooth = function() end,
                    })
                end
                return nil
            end

            local exec_called = false
            local orig_exec = Phases._action_charge_execute
            Phases._action_charge_execute = function()
                exec_called = true
            end

            -- 15" from origin, 2xSPD = 12", overshoot = 3" > 0.5" tolerance.
            Phases._action_charge_drag("u1", { 15, 1, 0 })

            assert.is_false(exec_called)
            assert.spy(_G.printToAll).was.called()

            Phases._action_charge_execute = orig_exec
            if State.current_activation then
                Actions.end_activation()
            end
        end)

        -- ==================================================================
        -- Phase 2H-16: finishing a charge on top of another unit's base
        -- used to pass because _action_charge_execute never overlap-checked
        -- its final destination. Mirrors _action_move's clamp_to_no_overlap.
        -- When the overlap is too deep to nudge, reject without spending AP
        -- (snap-back preserves the charger's position).
        -- ==================================================================

        it("rejects when drag destination overlaps another unit's base", function()
            local stats = { acc = 3, pow = "3/1", rng = 0, spd = 6, def = 3, hp = 5 }
            make_unit("u1", "player1", { guid = "ov_guid", position = { 0, 1, 0 }, stats = stats })
            make_unit("e1", "player2", { position = { 5, 1, 0 }, stats = stats })
            Actions.begin_activation("u1")
            local ap_before = State.current_activation.ap

            _G.getObjectFromGUID = function(guid)
                if guid == "ov_guid" then
                    return _tts_mock.make_object({
                        guid = "ov_guid",
                        setPositionSmooth = function() end,
                    })
                end
                return nil
            end

            local orig_validate = Movement.validate_charge
            Movement.validate_charge = function()
                return { valid = true }
            end
            local orig_clamp = Bridge.clamp_to_no_overlap
            Bridge.clamp_to_no_overlap = function()
                return nil -- deep overlap
            end
            local attack_called = false
            local orig_perform = Actions.perform_attack
            Actions.perform_attack = function()
                attack_called = true
            end

            Phases._action_charge_execute("u1", "e1", { 5, 1, 0 })

            assert.is_false(attack_called, "overlap should reject before the free attack")
            assert.are.equal(ap_before, State.current_activation.ap, "rejected charge must not spend AP")

            Movement.validate_charge = orig_validate
            Bridge.clamp_to_no_overlap = orig_clamp
            Actions.perform_attack = orig_perform
            if State.current_activation then
                Actions.end_activation()
            end
        end)
    end)
end)
