-- The event bus exactly as the ENGINE built it, captured before anything in
-- this file touches it. Every module-load `Events.on` registration in
-- phases.lua lands there at require time -- including the two on_phase_change
-- listeners that own the D4 / D5 turn-order prompts -- and describe("Phases")'s
-- before_each wipes all of them with Events.reset(). That is why most specs in
-- this file call Phases.start_* by hand.
--
-- The D4 / D5 specs are about that WIRING, so a hand-rolled stand-in listener
-- would make them pass for the wrong reason: they need the SHIPPED closure.
-- Declared FIRST so it runs before the reset (busted runs before_each hooks in
-- declaration order), and read-only -- it changes nothing for any other spec.
local engine_bus
before_each(function()
    if _G.Events and _G.Events.snapshot then
        engine_bus = _G.Events.snapshot()
    end
end)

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

---S50 W5 / W8: phases' granted destination answers are shape-checked through
---Movement.finite_xyz and fail CLOSED when it is missing. The Movement stubs in
---this file stand in for the whole module (movement.lua is never required
---here), so the granted-move ones carry this mirror of the real predicate:
---a table, keyed when `.x` is set, else an array, of three FINITE numbers.
local function stub_finite_xyz(pos)
    if type(pos) ~= "table" then
        return nil
    end
    local x, y, z
    if pos.x then
        x, y, z = pos.x, pos.y, pos.z
    else
        x, y, z = pos[1], pos[2], pos[3]
    end
    local function finite(n)
        return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
    end
    if finite(x) and finite(y) and finite(z) then
        return x, y, z
    end
    return nil
end

---Put back exactly the phases.lua on_phase_change listeners named by
---`source_ids`, taken from the pre-reset snapshot above.
---
---Selected by source_id rather than restoring the whole snapshot: the live bus
---also carries every other module any spec file has required by then (endgame,
---ui, bidding, ...), and dragging those in would make these specs depend on
---file order. Returns how many listeners it re-registered so the caller can
---assert it found the real thing -- a silent zero would be a spec that tests
---nothing.
---@param source_ids table array of source_id strings
---@return integer restored
local function restore_phase_listeners(source_ids)
    local restored = 0
    local list = engine_bus and engine_bus.handlers and engine_bus.handlers.on_phase_change or {}
    for _, entry in ipairs(list) do
        for _, sid in ipairs(source_ids) do
            if entry.source_id == sid then
                Events.on("on_phase_change", entry.fn, { source_id = entry.source_id, priority = entry.priority })
                restored = restored + 1
            end
        end
    end
    return restored
end

describe("Phases", function()
    require("config")
    require("state")
    require("events")
    require("hud_compat")
    require("phases")
    -- These two used to be required inside the before_each of the AP-skill /
    -- multi-target-picker / active-relic describes. `require` memoises, so
    -- only the FIRST of those hook runs ever published _G.APSkills and
    -- _G.ActiveRelics -- the rest silently relied on the global surviving
    -- from an earlier test. Both modules are pure definition tables with no
    -- load-time side effects, so hoisting them here is behaviour-neutral and
    -- makes the dependency honest.
    require("effects.skills")
    require("effects.active_relics")
    -- S25 Stage C (D5): the action-phase turn-order prompt hands control to
    -- Phases.start_action_phase, which asks Actions.get_next_activating_player
    -- who goes first. Most describes in this file stub _G.Actions; the D5 block
    -- deliberately does not -- pinning "the chosen player really activates
    -- first" against a stub would prove nothing. Required at describe-body
    -- scope alongside the rest (actions.lua has no load-time side effects: its
    -- only Events.on is inside a function body).
    require("actions")

    before_each(function()
        State.init()
        Events.reset()
    end)

    -- Phase 2H-29: standees can physically tip from collisions (e.g. with
    -- a husk) before validation snaps them back. Phases._snap_standee_to
    -- restores upright rotation alongside position so the standee returns
    -- un-flipped.
    describe("_snap_standee_to", function()
        local function _make_standee()
            local calls = { pos = nil, rot = nil }
            local obj = {
                getRotation = function()
                    return { x = 45, y = 90, z = 30 } -- physically tipped
                end,
                setPositionSmooth = function(_, p)
                    calls.pos = p
                end,
                setRotationSmooth = function(_, r)
                    calls.rot = r
                end,
            }
            -- TTS calls these via dot syntax: obj.setPositionSmooth(p), so
            -- wrap the closures to ignore the missing `self`.
            obj.setPositionSmooth = function(p)
                calls.pos = p
            end
            obj.setRotationSmooth = function(r)
                calls.rot = r
            end
            return obj, calls
        end

        it("calls setPositionSmooth with the supplied position", function()
            local obj, calls = _make_standee()
            Phases._snap_standee_to(obj, { 1, 2, 3 })
            assert.is_not_nil(calls.pos)
            assert.are.equal(1, calls.pos[1])
            assert.are.equal(3, calls.pos[3])
        end)

        it("zeroes X and Z rotation while preserving Y heading", function()
            local obj, calls = _make_standee()
            Phases._snap_standee_to(obj, { 0, 1, 0 })
            assert.is_not_nil(calls.rot, "expected setRotationSmooth to be called")
            assert.are.equal(0, calls.rot[1])
            assert.are.equal(90, calls.rot[2]) -- preserved
            assert.are.equal(0, calls.rot[3])
        end)

        it("is a no-op when obj is nil", function()
            -- Should not error.
            Phases._snap_standee_to(nil, { 0, 1, 0 })
        end)

        it("is a no-op when pos is nil", function()
            local obj, calls = _make_standee()
            Phases._snap_standee_to(obj, nil)
            assert.is_nil(calls.pos)
            assert.is_nil(calls.rot)
        end)

        it("position-only when standee lacks setRotationSmooth", function()
            local calls = { pos = nil }
            local obj = {
                setPositionSmooth = function(p)
                    calls.pos = p
                end,
            }
            Phases._snap_standee_to(obj, { 5, 1, 5 })
            assert.is_not_nil(calls.pos)
        end)
    end)

    describe("current", function()
        it("returns State.current_phase", function()
            State.current_phase = "deploy"
            assert.are.equal("deploy", Phases.current())
        end)
    end)

    describe("can_advance", function()
        it("returns true for gameplay phases", function()
            for _, phase in ipairs(Config.PHASES) do
                State.current_phase = phase
                local ok, _ = Phases.can_advance()
                assert.is_true(ok, "should be able to advance from " .. phase)
            end
        end)

        it("returns false for setup", function()
            State.current_phase = "setup"
            local ok, reason = Phases.can_advance()
            assert.is_false(ok)
            assert.is_truthy(reason)
        end)

        it("returns false for game_over", function()
            State.current_phase = "game_over"
            local ok, reason = Phases.can_advance()
            assert.is_false(ok)
            assert.is_truthy(reason)
        end)
    end)

    describe("start_game", function()
        it("transitions from setup to deploy", function()
            Phases.start_game()
            assert.are.equal("deploy", State.current_phase)
        end)

        it("fires on_phase_change event", function()
            local fired_old, fired_new
            Events.on("on_phase_change", function(old, new)
                fired_old = old
                fired_new = new
            end)
            Phases.start_game()
            assert.are.equal("setup", fired_old)
            assert.are.equal("deploy", fired_new)
        end)

        it("does not change round number", function()
            Phases.start_game()
            assert.are.equal(1, State.round)
        end)
    end)

    describe("advance", function()
        it("advances refresh to deploy", function()
            State.current_phase = "refresh"
            State.round = 2
            Phases.advance()
            assert.are.equal("deploy", State.current_phase)
        end)

        it("advances deploy to action", function()
            State.current_phase = "deploy"
            Phases.advance()
            assert.are.equal("action", State.current_phase)
        end)

        it("advances action to end_phase", function()
            State.current_phase = "action"
            Phases.advance()
            assert.are.equal("end_phase", State.current_phase)
        end)

        it("advances end_phase to refresh and increments round", function()
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance()
            assert.are.equal("refresh", State.current_phase)
            assert.are.equal(2, State.round)
        end)

        it("fires on_phase_change on each advance", function()
            State.current_phase = "deploy"
            local fired = false
            Events.on("on_phase_change", function()
                fired = true
            end)
            Phases.advance()
            assert.is_true(fired)
        end)

        it("passes old_phase and new_phase to on_phase_change", function()
            State.current_phase = "deploy"
            local got_old, got_new
            Events.on("on_phase_change", function(old, new)
                got_old = old
                got_new = new
            end)
            Phases.advance()
            assert.are.equal("deploy", got_old)
            assert.are.equal("action", got_new)
        end)

        it("returns new phase name", function()
            State.current_phase = "deploy"
            local result = Phases.advance()
            assert.are.equal("action", result)
        end)
    end)

    describe("setup phase placement gate", function()
        it("Phases.advance() refuses to leave setup until placement is done", function()
            State.current_phase = "setup"
            State.placement.stage = "terrain_size_large"
            Phases.advance()
            assert.are.equal("setup", State.current_phase)
            -- The on_placement_complete handler that flips stage→done is wiped
            -- by Events.reset() in before_each, so set the flag directly.
            State.placement.stage = "done"
            Phases.advance()
            assert.are.equal("refresh", State.current_phase)
        end)
    end)

    describe("full cycle", function()
        it("cycles through all phases correctly", function()
            -- Start game (round 1: setup → deploy, skip refresh)
            Phases.start_game()
            assert.are.equal("deploy", State.current_phase)
            assert.are.equal(1, State.round)

            Phases.advance() -- deploy → action
            assert.are.equal("action", State.current_phase)

            Phases.advance() -- action → end_phase
            assert.are.equal("end_phase", State.current_phase)

            Phases.advance() -- end_phase → refresh (round 2)
            assert.are.equal("refresh", State.current_phase)
            assert.are.equal(2, State.round)

            Phases.advance() -- refresh → deploy
            assert.are.equal("deploy", State.current_phase)
            assert.are.equal(2, State.round)
        end)
    end)

    describe("echo gain on refresh", function()
        it("grants echo to both players on refresh", function()
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance() -- → refresh, round becomes 2
            assert.are.equal(4, State.players.player1.echo) -- round 2 → 2*2=4
            assert.are.equal(4, State.players.player2.echo)
        end)

        it("echo gain follows ECHO_FORMULA", function()
            State.round = 4
            State.current_phase = "end_phase"
            Phases.advance() -- → refresh, round becomes 5
            assert.are.equal(10, State.players.player1.echo) -- round 5 → 2*5=10
        end)

        it("echo is cumulative", function()
            State.players.player1.echo = 3
            State.round = 1
            State.current_phase = "end_phase"
            Phases.advance() -- → refresh, round becomes 2
            assert.are.equal(7, State.players.player1.echo) -- 3 + 4 = 7
        end)

        it("does not grant echo in round 1 (refresh skipped via start_game)", function()
            Phases.start_game() -- setup → deploy, no refresh
            assert.are.equal(0, State.players.player1.echo)
            assert.are.equal(0, State.players.player2.echo)
        end)
    end)

    describe("unit refresh on refresh phase", function()
        it("unexhausts all exhausted units", function()
            State.add_test_unit({ unit_id = "u1", exhausted = true })
            State.add_test_unit({ unit_id = "u2", exhausted = true })
            State.add_test_unit({ unit_id = "u3", exhausted = false })
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance() -- → refresh
            assert.is_false(State.units.u1.exhausted)
            assert.is_false(State.units.u2.exhausted)
            assert.is_false(State.units.u3.exhausted)
        end)

        it("leaves already-refreshed units unchanged", function()
            State.add_test_unit({ unit_id = "u1", exhausted = false })
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance()
            assert.is_false(State.units.u1.exhausted)
        end)

        -- The refresh loop un-rotated the standee but never cleared the HUD
        -- "Activated" condition, so units exhausted by anything other than
        -- Actions.end_activation (Overwatch / Persist / Distract / Protection
        -- holders) stayed flagged for the rest of the game.
        it("clears the standee's Activated HUD flag when unexhausting", function()
            local flag = nil
            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid ~= "guid_refresh_flag" then
                    return orig(guid)
                end
                return {
                    getGUID = function()
                        return guid
                    end,
                    getRotation = function()
                        return { x = 0, y = 0, z = 90 }
                    end,
                    setRotation = function() end,
                    call = function(fn_name, params)
                        if fn_name == "ModifyCondition" and params.name == "Activated" then
                            flag = params.amount
                        end
                    end,
                }
            end
            State.add_test_unit({ unit_id = "u1", guid = "guid_refresh_flag", exhausted = true })
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance()
            _G.getObjectFromGUID = orig
            assert.is_false(State.units.u1.exhausted)
            assert.is_not_nil(flag, "refresh must clear the model's Activated flag")
            assert.is_true(flag < 0, "must use a clamped negative, not the amount=0 toggle branch")
        end)

        -- Phase A2: standee rotation is dead weight — HudCompat.set_activated
        -- is the only exhaust signal now. Prove the getRotation/setRotation
        -- un-rotate pair is genuinely gone (not just unused) by handing the
        -- refresh loop a standee mock with NO getRotation method at all: if
        -- the loop still calls it, this throws.
        it("does not require getRotation on the standee", function()
            local activated_calls = {}
            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid ~= "guid_no_getrotation" then
                    return orig(guid)
                end
                return {
                    getGUID = function()
                        return guid
                    end,
                    call = function(fn_name, params)
                        table.insert(activated_calls, { fn_name, params })
                    end,
                }
            end
            State.add_test_unit({ unit_id = "u1", guid = "guid_no_getrotation", exhausted = true })
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance()
            _G.getObjectFromGUID = orig
            assert.is_false(State.units.u1.exhausted)
            assert.is_true(#activated_calls > 0, "HudCompat.set_activated must still fire")
        end)
    end)

    describe("card draw on refresh phase", function()
        it("draws 2 cards per player", function()
            State.players.player1.deck = { "card_a", "card_b", "card_c" }
            State.players.player2.deck = { "card_d", "card_e", "card_f" }
            State.players.player1.hand = {}
            State.players.player2.hand = {}
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance() -- → refresh
            assert.are.equal(2, #State.players.player1.hand)
            assert.are.equal(1, #State.players.player1.deck)
            assert.are.equal("card_a", State.players.player1.hand[1])
            assert.are.equal("card_b", State.players.player1.hand[2])
            assert.are.equal(2, #State.players.player2.hand)
        end)

        it("fires on_card_drawn event for each card", function()
            local drawn = {}
            Events.on("on_card_drawn", function(card, player_key)
                table.insert(drawn, { card = card, player = player_key })
            end)
            State.players.player1.deck = { "x", "y" }
            State.players.player2.deck = { "z", "w" }
            State.players.player1.hand = {}
            State.players.player2.hand = {}
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance()
            assert.are.equal(4, #drawn) -- 2 per player
            assert.are.equal("x", drawn[1].card)
            assert.are.equal("player1", drawn[1].player)
        end)

        it("empty deck sets deck_empty_loss flag", function()
            State.players.player1.deck = {} -- empty
            State.players.player2.deck = { "a", "b", "c" }
            State.players.player1.hand = {}
            State.players.player2.hand = {}
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance()
            assert.is_true(State.players.player1.deck_empty_loss)
            assert.is_nil(State.players.player2.deck_empty_loss)
            assert.are.equal(0, #State.players.player1.hand)
        end)

        it("partial deck draws what it can then sets loss flag", function()
            State.players.player1.deck = { "only_one" } -- 1 card, needs 2
            State.players.player1.hand = {}
            State.players.player2.deck = { "a", "b" }
            State.players.player2.hand = {}
            State.current_phase = "end_phase"
            State.round = 1
            Phases.advance()
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("only_one", State.players.player1.hand[1])
            assert.is_true(State.players.player1.deck_empty_loss)
        end)
    end)

    describe("deploy phase: staging-then-place per player", function()
        local stage_calls, place_calls

        before_each(function()
            stage_calls = {}
            place_calls = {}
            _G.Bridge = _G.Bridge or {}
            _G.Bridge.get_deployable_cards = function()
                return {}
            end
            _G.Bridge.stage_unit = function(pk, name, _card_obj)
                table.insert(stage_calls, { pk = pk, name = name })
                State.deploy_state.staged[pk] = State.deploy_state.staged[pk] or {}
                table.insert(State.deploy_state.staged[pk], { card_name = name })
                return { valid = true }
            end
            _G.Bridge.place_unit = function(pk, idx, _pos, _obj)
                table.insert(place_calls, { pk = pk, idx = idx })
                table.remove(State.deploy_state.staged[pk], idx)
                return { valid = true, unit_id = "u_" .. pk .. "_" .. tostring(#place_calls) }
            end
            -- Legacy single-shot deploy_unit kept available for spell-cast paths;
            -- the main-flow staging+placing path no longer calls it.
            _G.Bridge.deploy_unit = function()
                return { valid = true, unit_id = "u_legacy" }
            end
        end)

        it("start_deploy_phase begins in staging sub-phase for initiative holder", function()
            State.initiative = "player2"
            State.current_phase = "deploy"
            State._decision_auto_resolver = nil
            Phases.start_deploy_phase()
            assert.is_not_nil(State.deploy_state)
            assert.are.equal("staging", State.deploy_state.sub_phase)
            assert.are.equal("player2", State.deploy_state.active_deployer)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_select", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("prompts with empty deployable (no auto-pass) so player stays in control", function()
            State.initiative = "player1"
            State.current_phase = "deploy"
            State._decision_auto_resolver = nil
            Phases.start_deploy_phase()
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_select", State.pending_decision.type)
            assert.are.equal(0, #State.pending_decision.context.deployable)
            assert.are.equal("deploy", State.current_phase)
        end)

        it("confirming a stage calls Bridge.stage_unit and re-prompts the SAME player", function()
            _G.Bridge.get_deployable_cards = function(pk)
                if pk == "player1" then
                    return { { card_name = "Soldier", echo_cost = 5 } }
                end
                return {}
            end
            State.initiative = "player1"
            State.current_phase = "deploy"
            local prompts = {}
            local resolved = 0
            State._decision_auto_resolver = function(d)
                if d.type == "deploy_select" then
                    table.insert(prompts, { pk = d.player_key, sub = State.deploy_state.sub_phase })
                    resolved = resolved + 1
                    if resolved == 1 then
                        return { card_name = "Soldier", position = { 0, 1, 0 } }
                    end
                    return "pass" -- abort to terminate the loop
                elseif d.type == "deploy_place" then
                    return "done"
                end
            end
            Phases.start_deploy_phase()
            assert.are.equal(1, #stage_calls)
            assert.are.equal("player1", stage_calls[1].pk)
            assert.are.equal("Soldier", stage_calls[1].name)
            -- Re-prompted same player after staging (still in staging sub-phase).
            assert.is_true(#prompts >= 2)
            assert.are.equal("player1", prompts[1].pk)
            assert.are.equal("staging", prompts[1].sub)
            assert.are.equal("player1", prompts[2].pk)
            assert.are.equal("staging", prompts[2].sub)
        end)

        it("done_staging with staged>0 transitions to placing sub-phase for same player", function()
            _G.Bridge.get_deployable_cards = function()
                return { { card_name = "Soldier", echo_cost = 5 } }
            end
            State.initiative = "player1"
            State.current_phase = "deploy"
            local saw_place_for_p1 = false
            local saw_place_pk
            local resolved = 0
            State._decision_auto_resolver = function(d)
                if d.type == "deploy_select" then
                    resolved = resolved + 1
                    if resolved == 1 then
                        return { card_name = "Soldier", position = { 0, 1, 0 } }
                    end
                    return "done_staging"
                elseif d.type == "deploy_place" then
                    if d.player_key == "player1" then
                        saw_place_for_p1 = true
                        saw_place_pk = d.player_key
                    end
                    return "done"
                end
            end
            Phases.start_deploy_phase()
            assert.is_true(saw_place_for_p1, "should prompt deploy_place for player1 after done_staging")
            assert.are.equal("player1", saw_place_pk)
        end)

        it("done_staging with staged==0 (early Pass) routes through item_equip then switches player", function()
            _G.Bridge.get_deployable_cards = function()
                return {}
            end
            State.initiative = "player1"
            State.current_phase = "deploy"
            local select_pks = {}
            State._decision_auto_resolver = function(d)
                if d.type == "deploy_select" then
                    table.insert(select_pks, d.player_key)
                    return "pass"
                elseif d.type == "deploy_place" then
                    return "done"
                elseif d.type == "deploy_equip_select" then
                    -- Phase 2H-45: items are equippable even when no units
                    -- were staged. Click Done Equipping to end the turn.
                    return "done"
                end
            end
            Phases.start_deploy_phase()
            -- Both players prompted (staging) once each; no deploy_place ever shown.
            assert.are.equal("player1", select_pks[1])
            assert.are.equal("player2", select_pks[2])
            assert.are.equal("action", State.current_phase)
        end)

        it("placing a model calls Bridge.place_unit; emptying staged switches to other player", function()
            _G.Bridge.get_deployable_cards = function(pk)
                if pk == "player1" then
                    return { { card_name = "Soldier", echo_cost = 5 } }
                end
                return {}
            end
            State.initiative = "player1"
            State.current_phase = "deploy"
            local p2_staged_seen = false
            local resolved_select = 0
            local resolved_place = 0
            State._decision_auto_resolver = function(d)
                if d.type == "deploy_select" then
                    resolved_select = resolved_select + 1
                    if d.player_key == "player2" then
                        p2_staged_seen = true
                        return "pass"
                    end
                    if resolved_select == 1 then
                        return { card_name = "Soldier", position = { 0, 1, 0 } }
                    end
                    return "done_staging"
                elseif d.type == "deploy_place" then
                    resolved_place = resolved_place + 1
                    return { staged_idx = 1, position = { 5, 1, 5 }, standee_obj = nil }
                elseif d.type == "deploy_equip_select" then
                    -- Phase 2H-45: after placing, equip_select is the new
                    -- sub-phase. Skip it to keep this test focused on the
                    -- placing→other-player handoff.
                    return "done"
                end
            end
            Phases.start_deploy_phase()
            assert.are.equal(1, #place_calls)
            assert.are.equal("player1", place_calls[1].pk)
            assert.is_true(p2_staged_seen, "after P1 places everything, P2 should be prompted to stage")
        end)

        it("both players done → phase advances to action", function()
            _G.Bridge.get_deployable_cards = function()
                return {}
            end
            State.initiative = "player1"
            State.current_phase = "deploy"
            State._decision_auto_resolver = function(d)
                if d.type == "deploy_select" then
                    return "pass"
                elseif d.type == "deploy_equip_select" then
                    return "done"
                end
            end
            Phases.start_deploy_phase()
            assert.are.equal("action", State.current_phase)
        end)
    end)

    -- =========================================================
    -- D4 (game_rules.md:120): "The initiative player CHOOSES who deploys
    -- first." The engine hardwired `local first = State.initiative` inside
    -- Phases.start_deploy_phase, so the choice was never offered -- one of the
    -- 13 engine-vs-rules divergences in docs/architecture/game_sequence.md.
    -- =========================================================
    describe("D4: the initiative player chooses who deploys first", function()
        before_each(function()
            State._decision_auto_resolver = nil
            _G.Bridge = _G.Bridge or {}
            _G.Bridge.get_deployable_cards = function()
                return {}
            end
            -- The SHIPPED listener, not a stand-in. Asserted non-zero so a
            -- renamed source_id turns this whole block red instead of quietly
            -- testing an empty bus.
            assert.are.equal(
                1,
                restore_phase_listeners({ "phases_deploy_start" }),
                "phases.lua's deploy-phase listener was not found on the bus by source_id"
            )
        end)

        ---Enter the deploy phase the way the engine does: advance out of
        ---refresh, which fires on_phase_change.
        local function enter_deploy()
            State.current_phase = "refresh"
            State.round = 2
            Phases.advance()
            assert.are.equal("deploy", State.current_phase)
        end

        it("prompts the initiative holder and assigns NOTHING until they answer", function()
            State.initiative = "player2"
            enter_deploy()
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_order", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.is_nil(State.deploy_state, "the deploy order must not be assigned before the choice is made")
        end)

        it("choosing the opponent makes the OPPONENT deploy first", function()
            State.initiative = "player1"
            enter_deploy()
            State.resolve_decision({ first = "player2" })
            assert.is_not_nil(State.deploy_state)
            assert.are.equal("player2", State.deploy_state.active_deployer)
            assert.are.equal("player2", State.active_player)
            assert.are.equal("deploy_select", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("choosing themselves keeps the initiative holder deploying first", function()
            State.initiative = "player2"
            enter_deploy()
            State.resolve_decision({ first = "player2" })
            assert.are.equal("player2", State.deploy_state.active_deployer)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("a junk or missing choice falls back to the initiative holder", function()
            State.initiative = "player2"
            enter_deploy()
            State.resolve_decision(nil)
            assert.is_not_nil(State.deploy_state)
            assert.are.equal("player2", State.deploy_state.active_deployer)
        end)

        -- G1/G3: an unrenderable prompt must not strand the phase. main.lua
        -- treats a `false` return from UI_Decision.show as a refusal and calls
        -- on_refused; without one, the deploy phase would never start and the
        -- HUD would have nothing on it.
        it("on_refused starts the phase with the pre-D4 default instead of stranding it", function()
            State.initiative = "player2"
            enter_deploy()
            local d = State.pending_decision
            assert.is_function(d.on_refused)
            State.clear_pending_decision()
            d.on_refused(d)
            assert.is_not_nil(State.deploy_state, "the refusal stranded the deploy phase")
            assert.are.equal("player2", State.deploy_state.active_deployer)
        end)

        it("re-prompts every round -- the choice is not carried over", function()
            State.initiative = "player1"
            enter_deploy()
            State.resolve_decision({ first = "player2" })
            assert.are.equal("player2", State.deploy_state.active_deployer)

            enter_deploy()
            assert.are.equal("deploy_order", State.pending_decision.type)
            State.resolve_decision({ first = "player1" })
            assert.are.equal("player1", State.deploy_state.active_deployer)
        end)

        -- The prompt lives on the phase-entry listener, not inside
        -- start_deploy_phase, so a direct call assigns the order without
        -- re-prompting. Keeps every pre-D4 caller (and any future internal
        -- re-entry) working unchanged.
        -- Round 1 skips the refresh phase entirely (game_rules.md:109), so it
        -- reaches deploy through Phases.start_game rather than Phases.advance.
        -- Both paths fire on_phase_change, so both must raise D4 -- the round
        -- the choice matters most is the one where nobody is on the board yet.
        it("fires on round 1 too, which reaches deploy via start_game and never touches refresh", function()
            local saved_bidding = _G.Bidding
            _G.Bidding = nil -- the no-bidding branch of start_game: setup -> deploy
            State.initiative = "player2"
            State.current_phase = "setup"
            State.round = 1
            Phases.start_game()
            _G.Bidding = saved_bidding
            assert.are.equal("deploy", State.current_phase)
            assert.are.equal(1, State.round, "round 1 must not have advanced through refresh")
            assert.are.equal("deploy_order", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("a direct start_deploy_phase() call takes the argument, or the pre-D4 default", function()
            State.initiative = "player2"
            State.current_phase = "deploy"
            Phases.start_deploy_phase()
            assert.are.equal("player2", State.deploy_state.active_deployer)
            assert.are.equal("deploy_select", State.pending_decision.type)

            Phases.start_deploy_phase("player1")
            assert.are.equal("player1", State.deploy_state.active_deployer)
        end)
    end)

    -- =========================================================
    -- D5 (game_rules.md:148): "Initiative player chooses who activates first
    -- (or defers)." Deferring IS choosing the opponent to go first, so this is
    -- the same two-button shape as D4 -- defer is a LABEL on the second
    -- button, not a third state.
    -- =========================================================
    describe("D5: the initiative player chooses who activates first", function()
        before_each(function()
            State._decision_auto_resolver = nil
            _G.Bridge = _G.Bridge or {}
            _G.Bridge.show_activate_buttons = function() end
            _G.Bridge.clear_unit_buttons = function() end
            -- BOTH listeners: the priority-1 one rebuilds State.activation_order
            -- on entry and the priority-2 one raises the prompt. Restoring only
            -- the second would hide a reset that clobbers the choice.
            assert.are.equal(
                2,
                restore_phase_listeners({ "phases_action_reset", "phases_action_start" }),
                "phases.lua's action-phase listeners were not both found on the bus by source_id"
            )
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
        end)

        ---Enter the action phase the way the engine does.
        local function enter_action()
            State.current_phase = "deploy"
            Phases.advance()
            assert.are.equal("action", State.current_phase)
        end

        -- "BEFORE anyone is asked to activate" is the whole claim, so the type
        -- and player_key of the prompt cannot be the whole test: a listener that
        -- calls Phases.start_action_phase() and THEN prompts satisfies both
        -- while having already run Engagement.update(), assigned
        -- State.active_player, painted the Activate buttons and raised an
        -- action_select_unit decision -- which a bare set_pending_decision then
        -- clobbers, silently, because _prompt_activate sets no on_refused. So
        -- assert the SIDE EFFECTS of a premature start are absent, which is the
        -- shape D4's twin already uses (it asserts State.deploy_state is nil).
        it("prompts the initiative holder before anyone is asked to activate", function()
            local painted = 0
            _G.Bridge.show_activate_buttons = function()
                painted = painted + 1
            end
            State.initiative = "player2"
            State.active_player = "sentinel"

            enter_action()

            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_first_activator", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
            -- ⚠️ S30 W1 RETARGETED THIS ASSERTION. It used to read
            -- `assert.are.equal("sentinel", State.active_player)`, using the
            -- untouched sentinel as a PROXY for "start_action_phase has not run
            -- yet". _prompt_first_activator now writes active_player itself --
            -- deliberately, because the HUD banner reads it and was contradicting
            -- this very prompt ("P2 Turn" over "P1 Red ... you hold initiative")
            -- for the whole life of the question. So the sentinel can no longer
            -- tell a premature start from a correct one, and keeping it would be
            -- a guard that fails for the wrong reason.
            --
            -- The CLAIM is unchanged and the two assertions below carry it
            -- directly rather than by proxy: a listener that calls
            -- start_action_phase() and only then prompts reaches
            -- _prompt_activate, which paints Activate buttons (painted > 0) and
            -- raises action_select_unit -- clobbering this decision silently,
            -- since _prompt_activate sets no on_refused. Mutation-checked:
            -- moving Phases.start_action_phase() ahead of the prompt still
            -- reddens this test on `painted`.
            assert.are.equal(
                "player2",
                State.active_player,
                "the prompt must name its own seat as active, or the HUD banner contradicts it"
            )
            assert.is_nil(State.activation_order.first_activator, "nothing may pre-answer D5 on the player's behalf")
            assert.are.equal(0, painted, "Activate buttons were painted on a board nobody has been given yet")
        end)

        it("choosing the opponent (deferring) makes the OPPONENT activate first", function()
            State.initiative = "player1"
            enter_action()
            State.resolve_decision({ first = "player2" })
            assert.are.equal("player2", State.activation_order.first_activator)
            assert.are.equal("player2", State.active_player)
            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("choosing themselves keeps the initiative holder activating first", function()
            State.initiative = "player1"
            enter_action()
            State.resolve_decision({ first = "player1" })
            assert.are.equal("player1", State.activation_order.first_activator)
            assert.are.equal("player1", State.pending_decision.player_key)
        end)

        -- ===== THE HAZARD =====
        -- Forcing the order by PRE-WRITING State.activation_order.last_player
        -- produces the same activation order and passes every assertion above
        -- -- while silently disabling the Seize the Initiative swift window for
        -- the entire game, with nothing printed: Actions.begin_activation gates
        -- "first_activator_declared" on `last_player == nil`. This is the one
        -- failure mode the rest of the suite stays green through.
        it("forces the order WITHOUT pre-writing last_player, so the swift window still fires", function()
            State.initiative = "player1"
            enter_action()
            State.resolve_decision({ first = "player2" })

            assert.are.equal("player2", State.active_player)
            assert.is_nil(
                State.activation_order.last_player,
                "the order was forced by pre-writing last_player -- that kills the Seize the Initiative "
                    .. "window (actions.lua gates first_activator_declared on last_player == nil) for the "
                    .. "whole game, silently"
            )

            local windows = {}
            _G.SpellsSwift = {
                check_timing_window = function(name)
                    table.insert(windows, name)
                end,
            }
            local result = Actions.begin_activation("u2")
            assert.is_true(result.valid, "the chosen player could not actually activate: " .. tostring(result.reason))
            -- FIRST, not merely present: begin_activation opens this window
            -- before any state mutation, ahead of the enemy_activation_start /
            -- action_phase_any windows it also fires.
            assert.are.equal(
                "first_activator_declared",
                windows[1],
                "the Seize the Initiative window did not open on the chosen first activation"
            )
        end)

        -- 🔴 THE SEIZE WEDGE. Seize the Initiative resolves INSIDE
        -- Actions.begin_activation, in the first_activator_declared window that
        -- opens before any state mutation, and hands both the token and the
        -- first activation to the opponent (effects/spells_swift.lua).
        -- begin_activation then returns `{ valid = false, seized = true }`.
        --
        -- Phases._action_activate's invalid branch used to re-prompt the SAME
        -- `pk` unconditionally. That is right for every ordinary refusal ("that
        -- unit is exhausted"), where get_next_activating_player returns the same
        -- seat anyway -- but after a seize the answer has changed underneath it,
        -- so the loser of the initiative is offered its units forever and every
        -- click comes back "not this player's turn to activate". A refusal is a
        -- reason to re-ask whose turn it is, not to retry the same seat.
        it("a seized activation re-asks whose turn it is instead of re-prompting the same seat", function()
            State.initiative = "player1"
            enter_action()
            State.resolve_decision({ first = "player1" })
            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key, "precondition: player1 is on the clock")

            local chat = {}
            _G.printToAll = function(msg)
                table.insert(chat, tostring(msg))
            end

            -- The swift, as spells_swift.lua resolves it: the token AND the
            -- round's first activation move, before anything is mutated.
            -- S33 Stage C: the stub honours the HYBRID API, because
            -- Phases._action_activate now supplies a continuation and
            -- Actions.begin_activation delivers its answer through it. A stub
            -- that accepts `on_done` and never calls it strands the activation
            -- -- which is exactly what this stub did until S33, and the symptom
            -- was a nil State.pending_decision two assertions further down.
            _G.SpellsSwift = {
                check_timing_window = function(name, ctx, on_done)
                    local seized = false
                    if name == "first_activator_declared" then
                        State.initiative = "player2"
                        State.activation_order.first_activator = "player2"
                        ctx.initiative_seized = true
                        ctx.new_initiative = "player2"
                        seized = true
                    end
                    if on_done then
                        on_done({ responded = seized })
                    end
                end,
            }

            State.resolve_decision({ unit_id = "u1" })

            assert.are.equal(
                "player2",
                Actions.get_next_activating_player(),
                "precondition: the engine knows the answer changed -- this spec is about the driver ignoring it"
            )
            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal(
                "player2",
                State.pending_decision.player_key,
                "the seat that just LOST the initiative was offered its units again -- every click on them is "
                    .. "then rejected, and nothing else raises a prompt, so the action phase wedges"
            )
            assert.is_false(
                State.units.u1.exhausted,
                "a seized activation returns before any mutation: nothing exhausted, no AP spent"
            )
            -- The player-facing half: actions.lua's seize return carries no
            -- `reason`, so the generic branch prints "Cannot activate: unknown"
            -- for the one refusal that most needs explaining.
            assert.are.equal(1, #chat, "exactly one line explains the refusal")
            assert.is_not_nil(
                chat[1]:find("seized", 1, true),
                'the chat said "' .. tostring(chat[1]) .. '" -- a seized activation must name what happened'
            )
            assert.is_not_nil(chat[1]:find("player2", 1, true), "and who took it")
        end)

        it("on_refused starts the phase with the pre-D5 default instead of stranding it", function()
            State.initiative = "player2"
            enter_action()
            local d = State.pending_decision
            assert.is_function(d.on_refused)
            State.clear_pending_decision()
            d.on_refused(d)
            assert.are.equal("player2", State.activation_order.first_activator)
            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        -- The prompt fires on phase ENTRY only. Nothing in the engine re-enters
        -- start_action_phase mid-round today, but if anything ever does it must
        -- not re-open the turn-order question halfway through the phase.
        it("a direct start_action_phase() call does not re-raise the prompt", function()
            State.initiative = "player1"
            State.current_phase = "action"
            State.activation_order.first_activator = "player2"
            Phases.start_action_phase()
            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal("player2", State.activation_order.first_activator)
        end)

        -- 🔴 Asserting only that round 2's ANSWER took is true whether or not
        -- the reset dropped round 1's -- the second write lands on top either
        -- way. The measurable moment is the gap BETWEEN the two: after the
        -- priority-1 reset has rebuilt State.activation_order and the priority-2
        -- listener has raised the prompt, but before anyone answers it,
        -- first_activator must be nil. Carry the old value forward in the reset
        -- listener and only that assertion goes red.
        it("the choice is cleared on the next round's entry, not inherited", function()
            State.initiative = "player1"
            enter_action()
            State.resolve_decision({ first = "player2" })
            assert.are.equal("player2", State.activation_order.first_activator)

            -- Next round: units refresh, the phase is entered again.
            State.units.u1.exhausted = false
            State.units.u2.exhausted = false
            enter_action()
            assert.are.equal(
                "action_first_activator",
                State.pending_decision.type,
                "round 2 must ask again rather than reuse last round's answer"
            )
            assert.is_nil(
                State.activation_order.first_activator,
                "round 1's answer survived into round 2 -- the prompt is on screen with the previous "
                    .. "round's order already in force behind it, and refusing it (on_refused) would "
                    .. "start the phase on that stale answer instead of the initiative holder"
            )

            State.resolve_decision({ first = "player1" })
            assert.are.equal("player1", State.activation_order.first_activator)
            assert.are.equal("player1", State.pending_decision.player_key)
        end)
    end)

    -- =========================================================
    -- Deploy item-equip sub-phase (Phase 2H-45)
    -- =========================================================
    describe("deploy phase: item-equip sub-phase", function()
        local equip_calls
        local move_calls
        local saved_effect_registry
        local saved_engagement
        local saved_actions

        before_each(function()
            equip_calls = {}
            move_calls = {}
            _G.CARD_DB = _G.CARD_DB or {}
            _G.CARD_DB["TestItem"] = { card_type = "attachment", echo_cost = 1, rank = "basic", name = "TestItem" }
            _G.CARD_DB["TestItemElite"] =
                { card_type = "attachment", echo_cost = 1, rank = "elite", name = "TestItemElite" }
            _G.CARD_DB["TestBasicUnit"] = { card_type = "unit", echo_cost = 1, rank = "basic", name = "TestBasicUnit" }
            _G.Bridge = _G.Bridge or {}
            _G.Bridge.show_attack_target_buttons = function() end
            _G.Bridge.clear_unit_buttons = function() end
            _G.Bridge.move_card_to_attachment_slot = function(uid, guid)
                table.insert(move_calls, { unit_id = uid, card_guid = guid })
            end
            _G.Bridge.return_bid_card_to_hand = function() end
            _G.Bridge.hide_reinforcement_anchors = function() end
            saved_effect_registry = _G.EffectRegistry
            _G.EffectRegistry = {
                equip_attachment = function(uid, name)
                    table.insert(equip_calls, { unit_id = uid, item = name })
                    return true
                end,
                has_skill = function(_uid, _skill_name)
                    return nil
                end,
            }
            saved_engagement = _G.Engagement
            saved_actions = _G.Actions
        end)
        after_each(function()
            _G.EffectRegistry = saved_effect_registry
            _G.Engagement = saved_engagement
            _G.Actions = saved_actions
            if _G.CARD_DB then
                _G.CARD_DB["TestItem"] = nil
                _G.CARD_DB["TestItemElite"] = nil
                _G.CARD_DB["TestBasicUnit"] = nil
            end
        end)

        local function _seed_unit(uid, owner, card_name, opts)
            opts = opts or {}
            State.units[uid] = {
                owner = owner,
                card_name = card_name,
                position = opts.position or { 0, 1, 0 },
                guid = opts.guid or (uid .. "_guid"),
                skills = opts.skills or {},
                attachments = opts.attachments or {},
                stats = opts.stats or { spd = 5, hp = 5 },
            }
        end

        -- Live-TTS report 2026-05-20: prompt to equip items should appear
        -- only when there's actually something to equip. If the player's
        -- hand has zero attachment cards, skip equip and hand off the
        -- turn — surfacing the prompt with no path forward is dead UX.
        it("regression: skips item_equip when hand has zero attachment cards", function()
            State.current_phase = "deploy"
            State.players.player1.hand = { "SomeUnit", "SomeSpell" }
            _G.CARD_DB["SomeUnit"] = { card_type = "unit", echo_cost = 1, rank = "basic", name = "SomeUnit" }
            _G.CARD_DB["SomeSpell"] = { card_type = "channel", echo_cost = 1, rank = "basic", name = "SomeSpell" }
            -- Pre-mark P2 as already done so the engine hand-off after
            -- _deploy_player_done(P1) advances straight to action — no
            -- need to stub P2's staging path.
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = true },
            }
            State._decision_auto_resolver = nil
            Phases._prompt_deploy_equip("player1")
            -- With the fix, _prompt_deploy_equip sees no attachments in
            -- hand and skips straight to _deploy_player_done(p1). Since
            -- p2 was pre-marked done, both done → advance to action with
            -- no prompt left on screen. Without the fix, the engine
            -- prompts deploy_equip_select and pending_decision is set.
            assert.is_nil(
                State.pending_decision,
                "expected no deploy_equip_select prompt when hand has zero attachment cards"
            )
            assert.are.equal("action", State.current_phase)
            _G.CARD_DB["SomeUnit"] = nil
            _G.CARD_DB["SomeSpell"] = nil
        end)

        -- Live-TTS report 2026-05-20: Herald of Salvation (deployed previous
        -- round) rejected as "No valid targets to equip Great Shield" — its
        -- CARD_DB entry has no `rank` field, so the rank filter saw it as
        -- rank 0 and rejected the basic-rank item. Reforge's equivalent
        -- check (skills.lua:969) gates the rank comparison on both cards
        -- having a rank; we must mirror that.
        it("regression: includes units whose CARD_DB entry has no rank field", function()
            _seed_unit("u_unranked", "player1", "UnrankedUnit", { guid = "uguid" })
            _G.CARD_DB["UnrankedUnit"] = { card_type = "unit", echo_cost = 1, name = "UnrankedUnit" } -- no rank
            local got = Phases._get_equip_targets("player1", "TestItem") -- basic-rank item
            local ids = {}
            for _, e in ipairs(got) do
                ids[e.unit_id] = true
            end
            assert.is_true(ids["u_unranked"], "unranked unit must accept any-rank item")
            _G.CARD_DB["UnrankedUnit"] = nil
        end)

        it("shows equip prompt when hand contains at least one attachment", function()
            State.players.player1.hand = { "TestItem" }
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            State._decision_auto_resolver = nil
            Phases._prompt_deploy_equip("player1")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_equip_select", State.pending_decision.type)
        end)

        -- Live-TTS report 2026-05-20: passing on staging (no units to deploy)
        -- skipped the equip step entirely. Items must be equippable without
        -- deploying new units — round 2+ players often have battlefield
        -- units from prior rounds and want to equip them without staging.
        it("regression: empty staging (Done Staging with 0 staged) still routes through item_equip", function()
            State.initiative = "player1"
            State.current_phase = "deploy"
            -- Player holds an attachment so the equip prompt isn't auto-
            -- skipped (auto-skip is exercised by its own dedicated test).
            State.players.player1.hand = { "TestItem" }
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "staging",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            State._decision_auto_resolver = nil
            Phases._deploy_done_staging("player1")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_equip_select", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
        end)

        it("after placing finishes, transitions to item_equip sub-phase (deploy_equip_select prompt)", function()
            State.initiative = "player1"
            State.current_phase = "deploy"
            State.players.player1.hand = { "TestItem" }
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "placing",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            State._decision_auto_resolver = nil
            Phases._prompt_deploy_place("player1")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_equip_select", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal("item_equip", State.deploy_state.sub_phase)
        end)

        it("done from item_equip passes turn to the other player (staging)", function()
            State.initiative = "player1"
            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            _G.Bridge.get_deployable_cards = function()
                return {}
            end
            State._decision_auto_resolver = function(d)
                if d.type == "deploy_equip_select" then
                    return "done"
                elseif d.type == "deploy_select" then
                    return "pass"
                end
            end
            Phases._prompt_deploy_equip("player1")
            -- After P1 'done', flow passes to P2 staging and they pass → action.
            assert.are.equal("action", State.current_phase)
        end)

        it("_get_equip_targets includes own + unengaged units, excludes enemies", function()
            _seed_unit("u_own", "player1", "TestBasicUnit")
            _seed_unit("u_enemy", "player2", "TestBasicUnit")
            local got = Phases._get_equip_targets("player1", "TestItem")
            local ids = {}
            for _, e in ipairs(got) do
                ids[e.unit_id] = true
            end
            assert.is_true(ids["u_own"])
            assert.is_nil(ids["u_enemy"])
        end)

        it("_get_equip_targets excludes engaged own units", function()
            _seed_unit("u_engaged", "player1", "TestBasicUnit")
            _seed_unit("u_free", "player1", "TestBasicUnit", { position = { 50, 1, 50 } })
            _G.Engagement = _G.Engagement or {}
            local orig_is = Engagement.is_engaged
            Engagement.is_engaged = function(uid)
                return uid == "u_engaged"
            end
            local got = Phases._get_equip_targets("player1", "TestItem")
            Engagement.is_engaged = orig_is
            local ids = {}
            for _, e in ipairs(got) do
                ids[e.unit_id] = true
            end
            assert.is_nil(ids["u_engaged"])
            assert.is_true(ids["u_free"])
        end)

        -- Live-TTS report 2026-05-21: Cabra Mauler (basic-rank unit) rejected
        -- as a target for Feral Gauntlets (elite-rank item) during deploy
        -- phase. Per game_rules.md §4.2 ("Playing an item") deploy-phase
        -- equip has NO rank restriction — the rank rule is unique to
        -- Reforge's skill text and lives in _get_reforge_targets now.
        it("_get_equip_targets allows higher-rank items on lower-rank units (no rank gate at deploy)", function()
            _seed_unit("u_basic", "player1", "TestBasicUnit")
            local got_basic = Phases._get_equip_targets("player1", "TestItem")
            assert.are.equal(1, #got_basic)
            local got_elite = Phases._get_equip_targets("player1", "TestItemElite")
            assert.are.equal(1, #got_elite, "deploy-phase equip must NOT enforce a rank restriction")
        end)

        it("_get_equip_targets excludes Clumsy units", function()
            _seed_unit("u_clumsy", "player1", "TestBasicUnit", { skills = { { name = "Clumsy", level = 1 } } })
            _seed_unit("u_normal", "player1", "TestBasicUnit", { position = { 10, 1, 10 } })
            local got = Phases._get_equip_targets("player1", "TestItem")
            local ids = {}
            for _, e in ipairs(got) do
                ids[e.unit_id] = true
            end
            assert.is_nil(ids["u_clumsy"])
            assert.is_true(ids["u_normal"])
        end)

        it("_get_equip_targets excludes units with full item slot", function()
            _seed_unit("u_full", "player1", "TestBasicUnit", { attachments = { "TestItem" } })
            local got = Phases._get_equip_targets("player1", "TestItem")
            assert.are.equal(0, #got)
        end)

        it("_deploy_equip_drop rejects insufficient echo and re-prompts deploy_equip_select", function()
            State.players.player1.echo = 0
            State.players.player1.hand = { "TestItem" }
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            State._decision_auto_resolver = nil
            Phases._deploy_equip_drop("player1", "TestItem", nil)
            -- Echo not deducted, equip never called, prompt restored.
            assert.are.equal(0, State.players.player1.echo)
            assert.are.equal(0, #equip_calls)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_equip_select", State.pending_decision.type)
        end)

        it("_deploy_equip_drop with no valid targets returns card to hand and re-prompts", function()
            State.players.player1.echo = 3
            State.players.player1.hand = { "TestItem" }
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            -- No units on the battlefield.
            State._decision_auto_resolver = nil
            Phases._deploy_equip_drop("player1", "TestItem", nil)
            assert.are.equal(3, State.players.player1.echo)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_equip_select", State.pending_decision.type)
        end)

        it("_deploy_equip_drop with valid targets opens deploy_equip_target picker", function()
            State.players.player1.echo = 3
            State.players.player1.hand = { "TestItem" }
            _seed_unit("u_own", "player1", "TestBasicUnit")
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            State._decision_auto_resolver = nil
            Phases._deploy_equip_drop("player1", "TestItem", nil)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_equip_target", State.pending_decision.type)
            -- echo not yet debited (deferred to confirm)
            assert.are.equal(3, State.players.player1.echo)
        end)

        it("deploy_equip_target cancel returns card to hand, re-prompts equip_select, no debit", function()
            State.players.player1.echo = 3
            State.players.player1.hand = { "TestItem" }
            _seed_unit("u_own", "player1", "TestBasicUnit")
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            local resolved
            State._decision_auto_resolver = function(d)
                if d.type == "deploy_equip_target" then
                    return "cancel"
                elseif d.type == "deploy_equip_select" then
                    resolved = true
                    return nil
                end
            end
            Phases._deploy_equip_drop("player1", "TestItem", nil)
            assert.is_true(resolved)
            assert.are.equal(3, State.players.player1.echo)
            assert.are.equal(0, #equip_calls)
        end)

        -- Regression: live-TTS report — clicking the Target button immediately
        -- resolved the deploy_equip_target decision (clearing pending_decision),
        -- so when the player clicked Equip in the equip-confirm dialog the
        -- resolve was a no-op and the game froze. The fix is that
        -- _prompt_deploy_equip_target's pending_decision must stay alive while
        -- the equip-confirm dialog is up; main.lua's click handler shows
        -- the confirm dialog directly instead of resolving, and only the
        -- confirm-button path resolves the decision.
        it("regression: deploy_equip_target stays pending after drop (confirm flow drives resolve)", function()
            State.players.player1.echo = 3
            State.players.player1.hand = { "TestItem" }
            _seed_unit("u_own", "player1", "TestBasicUnit", { guid = "ownguid" })
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            State._decision_auto_resolver = nil
            local card_obj = {
                getGUID = function()
                    return "cardguid"
                end,
            }
            Phases._deploy_equip_drop("player1", "TestItem", card_obj)
            -- After the drop, the picker should be live and the engine must
            -- expose item_name + card_obj on the context so main.lua's click
            -- handler can hand them to show_equip_confirm.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("deploy_equip_target", State.pending_decision.type)
            assert.are.equal("TestItem", State.pending_decision.context.item_name)
            assert.are.equal(card_obj, State.pending_decision.context.card_obj)
            -- Resolving with just {target_id} (no confirmed) must NOT execute
            -- equip — that path is reserved for the equip-confirm Equip button.
            State.resolve_decision({ target_id = "u_own" })
            assert.are.equal(3, State.players.player1.echo, "echo must not be debited without confirmed=true")
            assert.are.equal(0, #equip_calls, "equip must not fire without confirmed=true")
        end)

        it("deploy_equip_target confirm path debits echo, equips, moves card, re-prompts", function()
            State.players.player1.echo = 3
            -- Two attachments in hand so the post-equip re-prompt isn't
            -- auto-skipped (the empty-hand auto-skip is exercised by its
            -- own dedicated test).
            State.players.player1.hand = { "TestItem", "TestItemElite" }
            _seed_unit("u_own", "player1", "TestBasicUnit", { guid = "ownguid" })
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            local mock_card_obj = {
                getGUID = function()
                    return "cardguid"
                end,
            }
            local select_seen = false
            State._decision_auto_resolver = function(d)
                if d.type == "deploy_equip_target" then
                    -- Player clicks on a valid target → engine forwards to
                    -- UI_Decision.show_equip_confirm. We short-circuit by
                    -- resolving directly with the target-pick payload that
                    -- includes a 'confirmed' flag so the engine path runs end-to-end.
                    return { target_id = "u_own", confirmed = true }
                elseif d.type == "deploy_equip_select" then
                    select_seen = true
                    return nil
                end
            end
            Phases._deploy_equip_drop("player1", "TestItem", mock_card_obj)
            -- After confirm: echo debited by 1, TestItem removed from hand,
            -- equip called, card moved, equip-select re-prompted for the
            -- remaining TestItemElite.
            assert.are.equal(2, State.players.player1.echo)
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("TestItemElite", State.players.player1.hand[1])
            assert.are.equal(1, #equip_calls)
            assert.are.equal("u_own", equip_calls[1].unit_id)
            assert.are.equal("TestItem", equip_calls[1].item)
            assert.are.equal(1, #move_calls)
            assert.are.equal("u_own", move_calls[1].unit_id)
            assert.are.equal("cardguid", move_calls[1].card_guid)
            assert.is_true(select_seen)
        end)
    end)

    describe("deck manipulation helpers", function()
        before_each(function()
            State.players.player1.deck = { "A", "B", "C", "D", "E" }
            State.players.player1.hand = { "X", "Y" }
            State.players.player1.discard = {}
        end)

        it("_shuffle_deck preserves length", function()
            Phases._shuffle_deck("player1")
            assert.are.equal(5, #State.players.player1.deck)
        end)

        it("_shuffle_deck changes order (statistical)", function()
            math.randomseed(42)
            local original = { "A", "B", "C", "D", "E" }
            Phases._shuffle_deck("player1")
            local same = true
            for i, v in ipairs(original) do
                if State.players.player1.deck[i] ~= v then
                    same = false
                    break
                end
            end
            -- With 5 elements and seed 42, extremely unlikely to stay the same
            assert.is_false(same)
        end)

        it("_peek_top returns N cards without modifying deck", function()
            local peeked = Phases._peek_top("player1", 3)
            assert.are.same({ "A", "B", "C" }, peeked)
            assert.are.equal(5, #State.players.player1.deck)
            assert.are.equal("A", State.players.player1.deck[1])
        end)

        it("_peek_top returns fewer if deck has fewer", function()
            State.players.player1.deck = { "Z" }
            local peeked = Phases._peek_top("player1", 3)
            assert.are.same({ "Z" }, peeked)
        end)

        it("_search_deck returns matching cards", function()
            local results = Phases._search_deck("player1", function(name)
                return name == "B" or name == "D"
            end)
            assert.are.same({ "B", "D" }, results)
            assert.are.equal(5, #State.players.player1.deck) -- unchanged
        end)

        it("_search_deck returns empty when no match", function()
            local results = Phases._search_deck("player1", function()
                return false
            end)
            assert.are.same({}, results)
        end)

        it("_remove_from_deck removes first occurrence", function()
            local removed = Phases._remove_from_deck("player1", "C")
            assert.are.equal("C", removed)
            assert.are.equal(4, #State.players.player1.deck)
            assert.are.same({ "A", "B", "D", "E" }, State.players.player1.deck)
        end)

        it("_remove_from_deck returns nil for missing card", function()
            local removed = Phases._remove_from_deck("player1", "Z")
            assert.is_nil(removed)
            assert.are.equal(5, #State.players.player1.deck)
        end)

        it("_put_on_bottom appends to end", function()
            Phases._put_on_bottom("player1", { "F", "G" })
            assert.are.equal(7, #State.players.player1.deck)
            assert.are.equal("F", State.players.player1.deck[6])
            assert.are.equal("G", State.players.player1.deck[7])
        end)

        it("_put_on_top prepends preserving order", function()
            Phases._put_on_top("player1", { "F", "G" })
            assert.are.equal(7, #State.players.player1.deck)
            assert.are.equal("F", State.players.player1.deck[1])
            assert.are.equal("G", State.players.player1.deck[2])
            assert.are.equal("A", State.players.player1.deck[3])
        end)

        it("_discard_from_hand moves card to discard", function()
            local discarded = Phases._discard_from_hand("player1", "X")
            assert.are.equal("X", discarded)
            assert.are.same({ "Y" }, State.players.player1.hand)
            assert.are.same({ "X" }, State.players.player1.discard)
        end)

        it("_discard_from_hand returns nil for missing card", function()
            local discarded = Phases._discard_from_hand("player1", "Z")
            assert.is_nil(discarded)
            assert.are.equal(2, #State.players.player1.hand)
        end)
    end)

    describe("AP-skill action flow", function()
        local saved_apskills, saved_card_db, saved_combat
        before_each(function()
            saved_apskills = APSkills
            saved_card_db = CARD_DB
            saved_combat = Combat
            -- Reset auto-resolver leakage from prior tests (the deploy-phase
            -- block sets it on State and busted's before_each in the outer
            -- describe doesn't clear it).
            State._decision_auto_resolver = nil
            -- Minimal CARD_DB and Combat stubs so _get_valid_skill_targets
            -- and the smite resolver guard don't trip on missing globals.
            _G.CARD_DB = { TestSeeker = { card_type = "seeker" }, TestEnemy = { card_type = "unit" } }
        end)
        after_each(function()
            _G.APSkills = saved_apskills
            _G.CARD_DB = saved_card_db
            _G.Combat = saved_combat
            State._decision_auto_resolver = nil
        end)

        it("_action_skill prompts for target when skill is a melee combat skill", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "vic", owner = "player2", card_name = "TestEnemy" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }

            _G.APSkills = {
                DEFINITIONS = { Smite = { ap_cost = 2, effect = "smite" } },
                get_available_skills = function()
                    return {}
                end,
                use_skill = function() end,
            }
            -- Stub Combat.validate_melee_attack to return valid for any pair.
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }

            Phases._action_skill("atk", "Smite")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_select_skill_target", State.pending_decision.type)
            assert.are.equal("Smite", State.pending_decision.context.skill_name)
            assert.are.equal(1, #State.pending_decision.context.valid_targets)
            assert.are.equal("vic", State.pending_decision.context.valid_targets[1].unit_id)
        end)

        it("_action_skill calls APSkills.use_skill when targets supplied", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "vic", owner = "player2", card_name = "TestEnemy" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }

            local use_calls = {}
            _G.APSkills = {
                DEFINITIONS = { Smite = { ap_cost = 2, effect = "smite" } },
                get_available_skills = function()
                    return {}
                end,
                use_skill = function(uid, name, targets, cb)
                    table.insert(use_calls, { uid = uid, name = name, targets = targets })
                    if cb then
                        cb({ valid = true })
                    end
                end,
            }
            _G.Combat = saved_combat -- not used in this test

            Phases._action_skill("atk", "Smite", { "vic" })
            assert.are.equal(1, #use_calls)
            assert.are.equal("atk", use_calls[1].uid)
            assert.are.equal("Smite", use_calls[1].name)
            assert.are.equal("vic", use_calls[1].targets[1])
        end)

        it("_action_skill prompts for target when skill is a ranged combat skill", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "vic", owner = "player2", card_name = "TestEnemy" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }

            _G.APSkills = {
                DEFINITIONS = { Bombardment = { ap_cost = 0, effect = "bombardment" } },
                get_available_skills = function()
                    return {}
                end,
                use_skill = function() end,
            }
            -- Bombardment targets are gathered via ranged-attack validation.
            _G.Combat = {
                validate_ranged_attack = function()
                    return { valid = true }
                end,
            }

            Phases._action_skill("atk", "Bombardment")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_select_skill_target", State.pending_decision.type)
            assert.are.equal("Bombardment", State.pending_decision.context.skill_name)
            assert.are.equal(1, #State.pending_decision.context.valid_targets)
            assert.are.equal("vic", State.pending_decision.context.valid_targets[1].unit_id)
            assert.are.equal("ranged", State.pending_decision.context.valid_targets[1].attack_type)
        end)

        it("_action_skill gathers Overwhelm targets via ranged validation, not melee", function()
            -- Regression (S8): Overwhelm performs a RANGED attack (its resolver
            -- calls Combat.validate_ranged_attack; SKILL_DB: "performs a ranged
            -- attack"), but was mis-bucketed in _SKILL_MELEE_COMBAT. The picker
            -- then validated candidates with melee reach and excluded enemies at
            -- range → "no valid target". Same defect class as Bombardment (S7).
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "vic", owner = "player2", card_name = "TestEnemy" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }

            _G.APSkills = {
                DEFINITIONS = { Overwhelm = { ap_cost = 2, effect = "overwhelm" } },
                get_available_skills = function()
                    return {}
                end,
                use_skill = function() end,
            }
            -- Enemy is at ranged distance, NOT in melee reach: melee invalid,
            -- ranged valid. The picker must use the ranged validator.
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = false, reason = "not in melee reach" }
                end,
                validate_ranged_attack = function()
                    return { valid = true }
                end,
            }

            Phases._action_skill("atk", "Overwhelm")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_select_skill_target", State.pending_decision.type)
            assert.are.equal("Overwhelm", State.pending_decision.context.skill_name)
            assert.are.equal(1, #State.pending_decision.context.valid_targets)
            assert.are.equal("vic", State.pending_decision.context.valid_targets[1].unit_id)
            assert.are.equal("ranged", State.pending_decision.context.valid_targets[1].attack_type)
        end)
    end)

    -- S11: shared sequential multi-target melee picker (Onslaught / Sweep).
    -- Onslaught (≤3, repeats allowed) and Sweep (exactly 2, distinct) both
    -- route through action_select_skill_target with multi_target metadata.
    describe("multi-target skill picker (Onslaught / Sweep)", function()
        local saved_apskills, saved_card_db, saved_combat, saved_action_skill, saved_prompt_action
        before_each(function()
            saved_apskills = APSkills
            saved_card_db = CARD_DB
            saved_combat = Combat
            saved_action_skill = Phases._action_skill
            saved_prompt_action = Phases._prompt_action
            State._decision_auto_resolver = nil
            _G.CARD_DB = { TestSeeker = { card_type = "seeker" }, TestEnemy = { card_type = "unit" } }
        end)
        after_each(function()
            _G.APSkills = saved_apskills
            _G.CARD_DB = saved_card_db
            _G.Combat = saved_combat
            Phases._action_skill = saved_action_skill
            Phases._prompt_action = saved_prompt_action
            State._decision_auto_resolver = nil
        end)

        it("_skill_needs_target is true for Sweep (melee combat skill)", function()
            assert.is_true(Phases._skill_needs_target({ effect = "sweep" }))
        end)

        it("_get_valid_skill_targets returns melee enemies for Sweep", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            State.add_test_unit({ unit_id = "v2", owner = "player2", card_name = "TestEnemy" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }
            local targets = Phases._get_valid_skill_targets("atk", "Sweep", { effect = "sweep" })
            assert.are.equal(2, #targets)
            assert.are.equal("melee", targets[1].attack_type)
        end)

        it("_prompt_skill_target injects max/min/distinct from multi_target (Onslaught)", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }
            Phases._prompt_skill_target(
                "atk",
                "Onslaught",
                { effect = "onslaught", multi_target = { max = 3, min = 1, distinct = false } }
            )
            local ctx = State.pending_decision.context
            assert.are.equal(3, ctx.max_targets)
            assert.are.equal(1, ctx.min_targets)
            assert.is_false(ctx.distinct)
        end)

        it("_prompt_skill_target injects distinct=true for Sweep", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            State.add_test_unit({ unit_id = "v2", owner = "player2", card_name = "TestEnemy" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }
            Phases._prompt_skill_target(
                "atk",
                "Sweep",
                { effect = "sweep", multi_target = { max = 2, min = 2, distinct = true } }
            )
            local ctx = State.pending_decision.context
            assert.are.equal(2, ctx.max_targets)
            assert.are.equal(2, ctx.min_targets)
            assert.is_true(ctx.distinct)
        end)

        it("_prompt_skill_target single-select default (no multi_target) → max_targets 1", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }
            Phases._prompt_skill_target("atk", "Smite", { effect = "smite" })
            assert.are.equal(1, State.pending_decision.context.max_targets)
        end)

        it("callback forwards full targets array (Onslaught {A,A,B}) to _action_skill", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            State.add_test_unit({ unit_id = "v2", owner = "player2", card_name = "TestEnemy" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }
            local got = nil
            Phases._action_skill = function(_uid, _name, targets)
                got = targets
            end
            Phases._prompt_skill_target(
                "atk",
                "Onslaught",
                { effect = "onslaught", multi_target = { max = 3, min = 1, distinct = false } }
            )
            State.pending_decision.callback({ targets = { "v1", "v1", "v2" } })
            assert.are.same({ "v1", "v1", "v2" }, got)
        end)

        it("callback forwards full targets array (Sweep {A,B}) to _action_skill", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            State.add_test_unit({ unit_id = "v2", owner = "player2", card_name = "TestEnemy" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }
            local got = nil
            Phases._action_skill = function(_uid, _name, targets)
                got = targets
            end
            Phases._prompt_skill_target(
                "atk",
                "Sweep",
                { effect = "sweep", multi_target = { max = 2, min = 2, distinct = true } }
            )
            State.pending_decision.callback({ targets = { "v1", "v2" } })
            assert.are.same({ "v1", "v2" }, got)
        end)

        it("callback single target_id still forwarded (legacy single-select)", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }
            local got = nil
            Phases._action_skill = function(_uid, _name, targets)
                got = targets
            end
            Phases._prompt_skill_target("atk", "Smite", { effect = "smite" })
            State.pending_decision.callback({ target_id = "v1" })
            assert.are.same({ "v1" }, got)
        end)

        it("callback cancel → _prompt_action, no _action_skill", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
            }
            local action_called, prompt_called = false, false
            Phases._action_skill = function()
                action_called = true
            end
            Phases._prompt_action = function()
                prompt_called = true
            end
            Phases._prompt_skill_target(
                "atk",
                "Onslaught",
                { effect = "onslaught", multi_target = { max = 3, min = 1, distinct = false } }
            )
            State.pending_decision.callback("cancel")
            assert.is_false(action_called)
            assert.is_true(prompt_called)
        end)

        it("Sweep with fewer than min distinct valid targets → guard re-prompts", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "v1", owner = "player2", card_name = "TestEnemy" })
            State.add_test_unit({ unit_id = "v2", owner = "player2", card_name = "TestEnemy" })
            -- Only v1 reachable; Sweep needs 2 distinct → guard must re-prompt.
            _G.Combat = {
                validate_melee_attack = function(_uid, tid)
                    return { valid = tid == "v1" }
                end,
            }
            local prompt_called = false
            Phases._prompt_action = function()
                prompt_called = true
            end
            State.pending_decision = nil
            Phases._prompt_skill_target(
                "atk",
                "Sweep",
                { effect = "sweep", multi_target = { max = 2, min = 2, distinct = true } }
            )
            assert.is_true(prompt_called)
            assert.is_nil(State.pending_decision)
        end)
    end)

    -- =========================================================
    -- 2026-08-06 hardening sweep, Site 3: the two Cleave drains. Both paint
    -- the board (Phases._get_cleave_targets -> _get_valid_attack_targets,
    -- Bridge.clear_unit_buttons, Bridge.show_attack_target_buttons) BARE
    -- immediately before State.set_pending_decision, and their after_fn is
    -- reachable ONLY from inside the decision (its callback or its
    -- on_refused). Bridge.clear_unit_buttons (bridge.lua:5173) and
    -- Bridge.show_attack_target_buttons (bridge.lua:4447) both do bare
    -- getObjectFromGUID + button mutation with no internal pcall, so stale
    -- TTS userdata throws straight through them.
    --
    -- _drain_retaliation_cleave is the worse of the two: it runs on the
    -- NON-ACTIVE seat mid-enemy-activation, downstream of
    -- Combat.resolve_retaliation / process_defeat -- i.e. inside
    -- advance-on-failure drain territory, where its after_fn is combat.lua's
    -- _finish (on_retaliation_resolved + the resolve_retaliation callback).
    -- =========================================================
    describe("_drain_cleave_attacks (guarded terminal)", function()
        local saved_bridge, saved_actions, saved_combat
        local dropped
        before_each(function()
            State._decision_auto_resolver = nil
            saved_bridge = _G.Bridge
            saved_actions = _G.Actions
            saved_combat = _G.Combat
            dropped = 0
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function() end,
            }
            _G.Actions = {
                has_free_melee_attack = function()
                    return true
                end,
                use_free_melee_attack = function()
                    dropped = dropped + 1
                    return true
                end,
                perform_attack = function() end,
            }
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }
            State.add_test_unit({ unit_id = "cleaver", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
        end)
        after_each(function()
            _G.Bridge = saved_bridge
            _G.Actions = saved_actions
            _G.Combat = saved_combat
        end)

        it("raises cleave_attack for the grant holder's seat on the happy path", function()
            local after = 0
            Phases._drain_cleave_attacks("cleaver", function()
                after = after + 1
            end)
            assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal(1, #State.pending_decision.context.targets)
            assert.are.equal(0, after, "not yet -- the decision is pending, waiting on the player")
        end)

        it(
            "on_refused mirrors decline exactly: clears the painted buttons, drops the grant "
                .. "(never banked) and calls after_fn once",
            function()
                local cleared = 0
                _G.Bridge.clear_unit_buttons = function()
                    cleared = cleared + 1
                end
                local after = 0
                Phases._drain_cleave_attacks("cleaver", function()
                    after = after + 1
                end)
                local on_refused = State.pending_decision.on_refused
                assert.is_not_nil(on_refused, "must have on_refused (G1) -- after_fn is reachable only from here")
                on_refused()
                assert.are.equal(1, after, "after_fn must run exactly once")
                assert.are.equal(1, dropped, "the free attack is lost, not banked for a later action")
                assert.is_true(cleared >= 1, "the red Target buttons this drain painted must not outlive it")
            end
        )

        it("still raises cleave_attack when Bridge.show_attack_target_buttons faults", function()
            _G.Bridge.show_attack_target_buttons = function()
                error("simulated Bridge fault")
            end
            local after = 0
            assert.has_no.errors(function()
                Phases._drain_cleave_attacks("cleaver", function()
                    after = after + 1
                end)
            end)
            assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type)
            State.pending_decision.on_refused()
            assert.are.equal(1, after, "on_refused resolved the decision this fault could have stranded")
        end)

        it(
            "still raises cleave_attack, and on_refused still hands back, when Bridge.clear_unit_buttons faults",
            function()
                _G.Bridge.clear_unit_buttons = function()
                    error("simulated Bridge fault")
                end
                local after = 0
                assert.has_no.errors(function()
                    Phases._drain_cleave_attacks("cleaver", function()
                        after = after + 1
                    end)
                end)
                assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type)
                -- on_refused clears the buttons too, so the SAME fault must not
                -- strand it: the clear sits between its entry and after_fn.
                assert.has_no.errors(function()
                    State.pending_decision.on_refused()
                end)
                assert.are.equal(1, after)
                assert.are.equal(1, dropped)
            end
        )

        it("still reaches after_fn (grant dropped, no stranded decision) when _get_cleave_targets faults", function()
            _G.Combat.validate_melee_attack = function()
                error("simulated LoS fault")
            end
            local after = 0
            assert.has_no.errors(function()
                Phases._drain_cleave_attacks("cleaver", function()
                    after = after + 1
                end)
            end)
            assert.are.equal(1, after, "after_fn must still run -- otherwise the activation freezes")
            assert.are.equal(1, dropped, "an unknowable target list degrades to the no-target branch: grant lost")
            assert.is_nil(State.pending_decision, "no half-built prompt left occupying the slot")
        end)
    end)

    describe("_drain_retaliation_cleave (guarded terminal, non-active seat)", function()
        local saved_bridge, saved_actions, saved_combat
        before_each(function()
            State._decision_auto_resolver = nil
            saved_bridge = _G.Bridge
            saved_actions = _G.Actions
            saved_combat = _G.Combat
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function() end,
            }
            _G.Actions = {
                _resolve_free_attack = function() end,
            }
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }
            -- The retaliator is the NON-active player's unit; the active
            -- player is mid-activation and must get their turn back.
            State.active_player = "player1"
            State.add_test_unit({ unit_id = "revenant", owner = "player2" })
            State.add_test_unit({ unit_id = "foe", owner = "player1" })
        end)
        after_each(function()
            _G.Bridge = saved_bridge
            _G.Actions = saved_actions
            _G.Combat = saved_combat
        end)

        it("raises cleave_attack owned by the retaliating (non-active) seat on the happy path", function()
            local after = 0
            Phases._drain_retaliation_cleave("revenant", function()
                after = after + 1
            end)
            assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key, "the retaliator's seat, not the active one")
            assert.are.equal(0, after)
        end)

        it("on_refused clears the target buttons it painted and hands back to after_fn once", function()
            local cleared = 0
            _G.Bridge.clear_unit_buttons = function()
                cleared = cleared + 1
            end
            local after = 0
            Phases._drain_retaliation_cleave("revenant", function()
                after = after + 1
            end)
            local on_refused = State.pending_decision.on_refused
            assert.is_not_nil(on_refused, "must have on_refused (G1) -- combat.lua's _finish is only reachable here")
            on_refused()
            assert.are.equal(1, after)
            assert.is_true(
                cleared >= 1,
                "this prompt paints red Target buttons on the non-active seat; a refusal must clear them"
            )
            assert.are.equal("player1", State.active_player, "the refusal path touches no seat state")
        end)

        it("still raises cleave_attack when Bridge.show_attack_target_buttons faults", function()
            _G.Bridge.show_attack_target_buttons = function()
                error("simulated Bridge fault")
            end
            local after = 0
            assert.has_no.errors(function()
                Phases._drain_retaliation_cleave("revenant", function()
                    after = after + 1
                end)
            end)
            assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type)
            State.pending_decision.on_refused()
            assert.are.equal(1, after)
        end)

        it(
            "still raises cleave_attack, and on_refused still hands back, when Bridge.clear_unit_buttons faults",
            function()
                _G.Bridge.clear_unit_buttons = function()
                    error("simulated Bridge fault")
                end
                local after = 0
                assert.has_no.errors(function()
                    Phases._drain_retaliation_cleave("revenant", function()
                        after = after + 1
                    end)
                end)
                assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type)
                -- on_refused clears the buttons too, so the same fault must not
                -- strand it either: after_fn is combat.lua's _finish.
                assert.has_no.errors(function()
                    State.pending_decision.on_refused()
                end)
                assert.are.equal(1, after)
            end
        )

        it("still reaches after_fn (no stranded decision) when _get_cleave_targets faults", function()
            _G.Combat.validate_melee_attack = function()
                error("simulated LoS fault")
            end
            local after = 0
            assert.has_no.errors(function()
                Phases._drain_retaliation_cleave("revenant", function()
                    after = after + 1
                end)
            end)
            assert.are.equal(
                1,
                after,
                "after_fn is combat.lua's _finish -- stranding it stalls the whole retaliation chain"
            )
            assert.is_nil(State.pending_decision)
        end)
    end)

    -- Phase 2H-51: granted-action drain. After a free-action grant
    -- (Battle Cry / Valorous Command / Liastrum Stride / Adrenaline /
    -- Unstoppable Rush) fires into current_activation.granted_actions,
    -- _drain_granted_actions drives each ungated grant to the granting
    -- seat before returning control to the active unit via after_fn.
    describe("_drain_granted_actions (granted-action drain)", function()
        local saved_attack, saved_move, saved_ap, saved_bridge
        local range_calls
        before_each(function()
            State._decision_auto_resolver = nil
            -- Stash the real prompt helpers so we can substitute simulators.
            saved_attack = Phases._prompt_granted_attack
            saved_move = Phases._prompt_granted_move
            saved_ap = Phases._run_granted_ap_action
            -- The drain's terminal branch repaints the active unit's movement
            -- overlay; stub it explicitly so these specs don't depend on
            -- whatever _G.Bridge another spec file happened to leave behind.
            saved_bridge = _G.Bridge
            range_calls = {}
            _G.Bridge = {
                show_movement_range = function(uid)
                    table.insert(range_calls, uid)
                end,
            }
            Phases._action_mode = nil
        end)
        after_each(function()
            Phases._prompt_granted_attack = saved_attack
            Phases._prompt_granted_move = saved_move
            Phases._run_granted_ap_action = saved_ap
            _G.Bridge = saved_bridge
            Phases._action_mode = nil
        end)

        it("calls after_fn exactly once when there are no grants", function()
            State.current_activation = { unit_id = "atk", ap = 2, granted_actions = {} }
            local n = 0
            Phases._drain_granted_actions(function()
                n = n + 1
            end)
            assert.are.equal(1, n)
        end)

        it("calls after_fn once when current_activation has no granted_actions field", function()
            State.current_activation = { unit_id = "atk", ap = 2 }
            local n = 0
            Phases._drain_granted_actions(function()
                n = n + 1
            end)
            assert.are.equal(1, n)
        end)

        it("drives each grant in order, then calls after_fn once", function()
            State.current_activation = {
                unit_id = "atk",
                ap = 2,
                granted_actions = {
                    { unit_id = "a1", action = "attack" },
                    { unit_id = "a2", action = "move" },
                    { unit_id = "a3", action = "ap_action", ap_budget = 2 },
                },
            }
            local order = {}
            -- Each simulator marks its grant consumed (as execution would) and
            -- chains via continue, exactly like the real prompt helpers.
            Phases._prompt_granted_attack = function(entry, continue)
                table.insert(order, "attack:" .. entry.unit_id)
                entry.consumed = true
                continue()
            end
            Phases._prompt_granted_move = function(entry, continue)
                table.insert(order, "move:" .. entry.unit_id)
                entry.consumed = true
                continue()
            end
            Phases._run_granted_ap_action = function(entry, continue)
                table.insert(order, "ap:" .. entry.unit_id)
                entry.consumed = true
                continue()
            end
            local after = 0
            Phases._drain_granted_actions(function()
                after = after + 1
            end)
            assert.are.same({ "attack:a1", "move:a2", "ap:a3" }, order)
            assert.are.equal(1, after)
        end)

        it("terminates when a grant is declined (skipped, not consumed)", function()
            State.current_activation = {
                unit_id = "atk",
                ap = 2,
                granted_actions = {
                    { unit_id = "a1", action = "attack" },
                },
            }
            Phases._prompt_granted_attack = function(entry, continue)
                entry.skipped = true
                continue()
            end
            local after = 0
            Phases._drain_granted_actions(function()
                after = after + 1
            end)
            assert.are.equal(1, after)
        end)

        it("skips an unknown grant type so the loop terminates", function()
            State.current_activation = {
                unit_id = "atk",
                ap = 2,
                granted_actions = {
                    { unit_id = "a1", action = "bogus" },
                },
            }
            local after = 0
            Phases._drain_granted_actions(function()
                after = after + 1
            end)
            assert.are.equal(1, after)
            assert.is_true(State.current_activation.granted_actions[1].skipped)
        end)

        it("never reassigns current_activation (unit_id and ap unchanged)", function()
            local act = {
                unit_id = "atk",
                ap = 2,
                granted_actions = {
                    { unit_id = "a1", action = "attack" },
                    { unit_id = "a2", action = "move" },
                },
            }
            State.current_activation = act
            Phases._prompt_granted_attack = function(entry, continue)
                entry.consumed = true
                continue()
            end
            Phases._prompt_granted_move = function(entry, continue)
                entry.consumed = true
                continue()
            end
            Phases._drain_granted_actions(function() end)
            assert.are.equal(act, State.current_activation)
            assert.are.equal("atk", State.current_activation.unit_id)
            assert.are.equal(2, State.current_activation.ap)
        end)

        it("resets _action_mode to nil at drain exit", function()
            State.current_activation = { unit_id = "atk", ap = 2, granted_actions = {} }
            Phases._action_mode = "granted_move"
            Phases._drain_granted_actions(function() end)
            assert.is_nil(Phases._action_mode)
        end)

        -- Phase 2H-52: Battle Cry grants an attack-OR-move choice; the drain
        -- routes that grant to a combined-choice prompt, not straight to attack.
        it("dispatches an attack_or_move grant to _prompt_granted_choice", function()
            local saved_choice = Phases._prompt_granted_choice
            local got
            Phases._prompt_granted_choice = function(entry, continue)
                got = entry.unit_id
                entry.skipped = true
                continue()
            end
            State.current_activation = {
                unit_id = "atk",
                ap = 2,
                granted_actions = { { unit_id = "a1", action = "attack_or_move" } },
            }
            local after = 0
            Phases._drain_granted_actions(function()
                after = after + 1
            end)
            Phases._prompt_granted_choice = saved_choice
            assert.are.equal("a1", got)
            assert.are.equal(1, after)
        end)

        -- =========================================================
        -- 2026-08-06 hardening sweep, Site 1 (HIGHEST severity). The drain's
        -- no-entries branch repaints the active unit's movement overlay and
        -- then calls after_fn one line later. That Bridge call ran BARE, and
        -- Bridge.show_movement_range -> Bridge._render_overlays ->
        -- Global.setVectorLines has no internal pcall anywhere on the path
        -- (bridge.lua:2020, :2111): stale TTS userdata throws a CLR NRE right
        -- there. This is the TERMINAL of the ENTIRE granted-action system --
        -- every granted prompt's continue() funnels back through it, so a
        -- throw here defeats the careful on_refused/pcall hardening in
        -- _prompt_granted_move and _run_granted_ap_action all at once:
        -- after_fn (Phases._prompt_action, bound at phases.lua:1735-1737 for
        -- the spell tail and 1855-1857 for the skill tail) never runs and the
        -- turn freezes with nothing printed but one red "[decision callback
        -- failed]" line. Precedent for guarding this exact call:
        -- Legacies.guarded_bridge_call at lua/effects/legacies.lua:188-202.
        -- =========================================================
        it("repaints the active unit's movement overlay before after_fn on the happy path", function()
            State.current_activation = { unit_id = "atk", ap = 2, granted_actions = {} }
            local after = 0
            Phases._drain_granted_actions(function()
                after = after + 1
            end)
            assert.are.same({ "atk" }, range_calls)
            assert.are.equal(1, after)
        end)

        it("still calls after_fn exactly once when the terminal Bridge.show_movement_range faults", function()
            State.current_activation = { unit_id = "atk", ap = 2, granted_actions = {} }
            Phases._action_mode = "granted_move"
            _G.Bridge.show_movement_range = function()
                error("simulated Bridge fault")
            end
            local after = 0
            assert.has_no.errors(function()
                Phases._drain_granted_actions(function()
                    after = after + 1
                end)
            end)
            assert.are.equal(1, after, "after_fn (Phases._prompt_action) must still run -- otherwise the turn freezes")
            assert.is_nil(
                Phases._action_mode,
                "the granted sub-mode is cleared before the Bridge call, so it stays clear"
            )
        end)

        it(
            "a granted prompt's continue() still reaches after_fn when the terminal Bridge call faults "
                .. "(the sibling prompts' own hardening must not be defeated here)",
            function()
                State.current_activation = {
                    unit_id = "atk",
                    ap = 2,
                    granted_actions = { { unit_id = "a1", action = "move" } },
                }
                -- Stand in for the already-hardened _prompt_granted_move: it
                -- reaches its own terminal (continue) correctly, and that
                -- continue re-drains straight into the faulting branch.
                Phases._prompt_granted_move = function(entry, continue)
                    entry.skipped = true
                    continue()
                end
                _G.Bridge.show_movement_range = function()
                    error("simulated Bridge fault")
                end
                local after = 0
                assert.has_no.errors(function()
                    Phases._drain_granted_actions(function()
                        after = after + 1
                    end)
                end)
                assert.are.equal(1, after)
            end
        )
    end)

    -- Phase 2H-51 T2: the drain is injected at the two re-prompt points
    -- (_action_skill's use_skill callback, _action_spell's on_spell_done).
    -- A grant pushed during a skill/spell must be driven BEFORE the active
    -- unit's action_choose_action re-prompt.
    describe("granted-action drain wiring", function()
        local saved_apskills, saved_spells, saved_bridge, saved_uiengine, saved_attack
        before_each(function()
            State._decision_auto_resolver = nil
            saved_apskills = _G.APSkills
            saved_spells = _G.Spells
            saved_bridge = _G.Bridge
            saved_uiengine = _G.UI_Engine
            saved_attack = Phases._prompt_granted_attack
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function() end,
                show_movement_range = function() end,
            }
            _G.UI_Engine = nil
        end)
        after_each(function()
            _G.APSkills = saved_apskills
            _G.Spells = saved_spells
            _G.Bridge = saved_bridge
            _G.UI_Engine = saved_uiengine
            Phases._prompt_granted_attack = saved_attack
        end)

        it("drives a grant pushed by a skill before re-prompting the active unit", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "ally", owner = "player1", card_name = "TestAlly" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {}, granted_actions = {} }

            _G.APSkills = {
                DEFINITIONS = { Rally = { ap_cost = 2, effect = "rally" } },
                get_available_skills = function()
                    return {}
                end,
                use_skill = function(_uid, _name, _targets, cb)
                    table.insert(State.current_activation.granted_actions, { unit_id = "ally", action = "attack" })
                    cb({ valid = true })
                end,
            }

            local sequence = {}
            Phases._prompt_granted_attack = function(entry, continue)
                table.insert(sequence, "granted_attack")
                entry.consumed = true
                continue()
            end
            -- Wrap _prompt_action so we can observe ordering.
            local saved_prompt_action = Phases._prompt_action
            Phases._prompt_action = function()
                table.insert(sequence, "prompt_action")
                saved_prompt_action()
            end

            Phases._action_skill("atk", "Rally", { "ally" })
            Phases._prompt_action = saved_prompt_action

            assert.are.same({ "granted_attack", "prompt_action" }, sequence)
        end)

        it("drives a grant pushed by a spell before re-prompting the active unit", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "ally", owner = "player1", card_name = "TestAlly" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {}, granted_actions = {} }

            _G.Spells = {
                DEFINITIONS = { ["Battle Cry"] = {} },
                play_spell = function(_pk, _card, _targets, cb)
                    table.insert(State.current_activation.granted_actions, { unit_id = "ally", action = "attack" })
                    cb({ valid = true })
                end,
            }

            local sequence = {}
            Phases._prompt_granted_attack = function(entry, continue)
                table.insert(sequence, "granted_attack")
                entry.consumed = true
                continue()
            end
            local saved_prompt_action = Phases._prompt_action
            Phases._prompt_action = function()
                table.insert(sequence, "prompt_action")
                saved_prompt_action()
            end

            Phases._action_spell("player1", "Battle Cry", { "ally" })
            Phases._prompt_action = saved_prompt_action

            assert.are.same({ "granted_attack", "prompt_action" }, sequence)
        end)
    end)

    -- Phase 2H-51 T3: granted ATTACK prompt.
    describe("_prompt_granted_attack", function()
        local saved_combat, saved_bridge, saved_actions
        before_each(function()
            State._decision_auto_resolver = nil
            saved_combat = _G.Combat
            saved_bridge = _G.Bridge
            saved_actions = _G.Actions
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function() end,
            }
        end)
        after_each(function()
            _G.Combat = saved_combat
            _G.Bridge = saved_bridge
            _G.Actions = saved_actions
        end)

        it("auto-skips (skipped, continue, no decision) when ally has no valid target", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            -- No enemy units → _get_valid_attack_targets returns {}.
            local entry = { unit_id = "ally", action = "attack" }
            local continued = false
            Phases._prompt_granted_attack(entry, function()
                continued = true
            end)
            assert.is_true(entry.skipped)
            assert.is_true(continued)
            assert.is_nil(State.pending_decision)
        end)

        it("surfaces action_granted_attack_target for the ally's owner with valid targets", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }
            local entry = { unit_id = "ally", action = "attack" }
            Phases._prompt_granted_attack(entry, function() end)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_attack_target", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal("ally", State.pending_decision.context.unit_id)
            assert.are.equal(1, #State.pending_decision.context.targets)
        end)

        -- Guarded-terminal rule (S24 Stage 2). This was the last unhardened
        -- branch of _drain_granted_actions' dispatch switch: the sibling
        -- prompts (_prompt_granted_move / _prompt_granted_choice /
        -- _run_granted_ap_action) all pcall their pre-decision Bridge calls and
        -- carry on_refused, and this one did neither. `continue` is the sole
        -- route back to the drain's after_fn, so any fault froze the turn.
        describe("guarded terminal", function()
            local function two_units()
                State.add_test_unit({ unit_id = "ally", owner = "player1" })
                State.add_test_unit({ unit_id = "foe", owner = "player2" })
                _G.Combat = {
                    validate_melee_attack = function()
                        return { valid = true }
                    end,
                    validate_ranged_attack = function()
                        return { valid = false }
                    end,
                }
            end

            it("reaches continue when _get_valid_attack_targets throws", function()
                two_units()
                local saved = Phases._get_valid_attack_targets
                Phases._get_valid_attack_targets = function()
                    error("simulated Bridge fault")
                end
                local entry = { unit_id = "ally", action = "attack" }
                local continued = 0
                local ok = pcall(function()
                    Phases._prompt_granted_attack(entry, function()
                        continued = continued + 1
                    end)
                end)
                Phases._get_valid_attack_targets = saved

                assert.is_true(ok, "the fault must not escape _prompt_granted_attack")
                assert.are.equal(1, continued, "the drain's sole route back must still run exactly once")
                assert.is_true(entry.skipped, "a grant we cannot target for is not banked")
                assert.is_nil(State.pending_decision)
            end)

            it("still raises the decision when show_attack_target_buttons throws", function()
                two_units()
                _G.Bridge.show_attack_target_buttons = function()
                    error("simulated Bridge fault")
                end
                local entry = { unit_id = "ally", action = "attack" }
                local ok = pcall(function()
                    Phases._prompt_granted_attack(entry, function() end)
                end)

                assert.is_true(ok, "a painter fault must not abort before set_pending_decision")
                assert.is_not_nil(State.pending_decision, "the decision is what makes continue reachable")
                assert.are.equal("action_granted_attack_target", State.pending_decision.type)
            end)

            it("carries on_refused that clears buttons and continues exactly once", function()
                two_units()
                local cleared = 0
                _G.Bridge.clear_unit_buttons = function()
                    cleared = cleared + 1
                end
                local entry = { unit_id = "ally", action = "attack" }
                local continued = 0
                Phases._prompt_granted_attack(entry, function()
                    continued = continued + 1
                end)

                assert.is_function(State.pending_decision.on_refused, "G1: no on_refused strands the drain")
                State.pending_decision.on_refused()

                assert.are.equal(1, continued)
                assert.is_true(entry.skipped, "skipped must be set before continue, or the re-drain re-picks forever")
                assert.are.equal(1, cleared, "red Target buttons must not outlive the decision behind them")
            end)

            it("reaches continue even when the on_refused button clear throws", function()
                two_units()
                _G.Bridge.clear_unit_buttons = function()
                    error("simulated Bridge fault")
                end
                local entry = { unit_id = "ally", action = "attack" }
                local continued = 0
                Phases._prompt_granted_attack(entry, function()
                    continued = continued + 1
                end)

                local ok = pcall(State.pending_decision.on_refused)
                assert.is_true(ok, "the clear sits between on_refused's entry and continue -- it must be guarded")
                assert.are.equal(1, continued)
            end)
        end)

        it("Decline marks the entry skipped and continues without executing", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }
            local executed = false
            _G.Actions = {
                execute_granted_attack = function()
                    executed = true
                end,
            }
            local entry = { unit_id = "ally", action = "attack" }
            local continued = false
            Phases._prompt_granted_attack(entry, function()
                continued = true
            end)
            State.resolve_decision("decline")
            assert.is_true(entry.skipped)
            assert.is_false(executed)
            assert.is_true(continued)
        end)

        it("a target choice calls execute_granted_attack with the picked target then continues", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }
            local call = nil
            _G.Actions = {
                execute_granted_attack = function(uid, tid, atype, cb)
                    call = { uid = uid, tid = tid, atype = atype }
                    cb({ valid = true })
                end,
            }
            local entry = { unit_id = "ally", action = "attack" }
            local continued = false
            Phases._prompt_granted_attack(entry, function()
                continued = true
            end)
            State.resolve_decision({ target_id = "foe", attack_type = "melee" })
            assert.is_not_nil(call)
            assert.are.equal("ally", call.uid)
            assert.are.equal("foe", call.tid)
            assert.are.equal("melee", call.atype)
            assert.is_true(continued)
        end)
    end)

    -- Phase 2H-51 T4: granted MOVE prompt (non-active-unit drag).
    describe("_prompt_granted_move", function()
        local saved_bridge, saved_actions, saved_movement
        before_each(function()
            State._decision_auto_resolver = nil
            saved_bridge = _G.Bridge
            saved_actions = _G.Actions
            saved_movement = _G.Movement
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_movement_range = function() end,
                hide_movement_range = function() end,
            }
            _G.Movement = {
                finite_xyz = stub_finite_xyz,
                validate_move = function()
                    return { valid = true }
                end,
            }
            Phases._action_mode = nil
        end)
        after_each(function()
            _G.Bridge = saved_bridge
            _G.Actions = saved_actions
            _G.Movement = saved_movement
            Phases._action_mode = nil
        end)

        it("surfaces action_granted_move, enters granted_move mode, exposes no_retaliation", function()
            State.add_test_unit({ unit_id = "ally", owner = "player2" })
            local entry = { unit_id = "ally", action = "move", no_retaliation = true }
            Phases._prompt_granted_move(entry, function() end)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_move", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal("ally", State.pending_decision.context.unit_id)
            assert.is_true(State.pending_decision.context.no_retaliation)
            assert.are.equal("granted_move", Phases._action_mode)
        end)

        -- Finding 5 (2026-08-05 whole-branch review): this prompt is now a
        -- SHARED path Relentless Surge's `finish` depends on reaching (via
        -- `continue`) to satisfy its own G1 chain-back obligation, on top of
        -- pre-existing callers (Battle Cry, Adrenaline Rush, ...). Without
        -- on_refused, a render failure here strands `continue` forever with
        -- no error printed. The added on_refused must be the SAME
        -- drain-advancing behaviour a real Decline click produces, not a
        -- new shape.
        it(
            "on_refused mirrors decline exactly: clears granted_move mode, marks the entry skipped "
                .. "(grant not consumed), and calls continue()",
            function()
                State.add_test_unit({ unit_id = "ally", owner = "player2" })
                local entry = { unit_id = "ally", action = "move" }
                local continued = false
                Phases._prompt_granted_move(entry, function()
                    continued = true
                end)
                assert.are.equal("granted_move", Phases._action_mode)

                local on_refused = State.pending_decision.on_refused
                assert.is_not_nil(on_refused, "must have on_refused (G1) -- a render failure must not strand continue")
                on_refused()

                assert.is_true(continued, "continue() must run so the drain this prompt sits under can advance")
                assert.is_true(entry.skipped, "the grant is not consumed -- same as a real Decline")
                assert.is_nil(Phases._action_mode, "granted_move mode is cleared, same as a real Decline")
            end
        )

        -- =========================================================
        -- Task 6 review finding 3 (2026-08-05): Bridge.show_movement_range
        -- ran bare, BEFORE State.set_pending_decision -- the same shape
        -- _run_granted_ap_action's step() was hardened against in the
        -- previous round (see phases_spec.lua's "_run_granted_ap_action"
        -- describe block, "still raises action_granted_ap_choose ...
        -- faults" specs). Relentless Surge's `finish` is reachable ONLY
        -- from `continue`, which is reachable only from THIS decision
        -- resolving (or its on_refused) -- a fault here used to skip
        -- set_pending_decision entirely, stranding that chain-back with
        -- nothing printed (G1).
        -- =========================================================
        it(
            "still raises action_granted_move (the sole route back to continue) even when "
                .. "Bridge.show_movement_range faults before set_pending_decision",
            function()
                State.add_test_unit({ unit_id = "ally", owner = "player2" })
                _G.Bridge.show_movement_range = function()
                    error("simulated Bridge fault")
                end
                local entry = { unit_id = "ally", action = "move" }
                local continued = false
                assert.has_no.errors(function()
                    Phases._prompt_granted_move(entry, function()
                        continued = true
                    end)
                end)

                assert.are.equal(
                    "action_granted_move",
                    State.pending_decision and State.pending_decision.type,
                    "the decision must still be raised despite the fault"
                )
                assert.is_false(continued, "not yet -- the decision is still pending, waiting on the player")

                -- Prove the chain is genuinely intact, not just that a
                -- decision object happens to exist: on_refused must still
                -- drain-advance.
                local on_refused = State.pending_decision.on_refused
                on_refused()
                assert.is_true(continued, "on_refused resolved the decision this fault could have stranded")
            end
        )

        -- =========================================================
        -- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 3): the
        -- max_inches grant cap was invisible in every UI surface -- the
        -- decision context omitted it, the prompt text never mentioned it,
        -- and the range overlay always drew the unit's full SPD circle
        -- (Bridge.show_movement_range(uid) with no cap argument). A
        -- Relentless Surge grant on a fast unit (SPD well above 3) painted
        -- a misleadingly large legal-looking circle, then silently
        -- relocated the standee to 3" with only a chat line.
        -- =========================================================
        it("exposes max_inches on the decision context when the grant carries one (fix round 1, finding 3)", function()
            State.add_test_unit({ unit_id = "ally", owner = "player2" })
            local entry = { unit_id = "ally", action = "move", max_inches = 3 }
            Phases._prompt_granted_move(entry, function() end)
            assert.are.equal(3, State.pending_decision.context.max_inches)
        end)

        it("omits max_inches from the context when the grant does not carry one (unchanged pre-fix shape)", function()
            State.add_test_unit({ unit_id = "ally", owner = "player2" })
            local entry = { unit_id = "ally", action = "move" }
            Phases._prompt_granted_move(entry, function() end)
            assert.is_nil(State.pending_decision.context.max_inches)
        end)

        it(
            "forwards entry.max_inches to Bridge.show_movement_range as a SECOND argument, so the overlay "
                .. "can draw the grant's cap instead of the unit's full SPD circle (fix round 1, finding 3)",
            function()
                local seen_uid, seen_max
                _G.Bridge.show_movement_range = function(uid, max_inches)
                    seen_uid, seen_max = uid, max_inches
                end
                State.add_test_unit({ unit_id = "ally", owner = "player2" })
                local entry = { unit_id = "ally", action = "move", max_inches = 3 }
                Phases._prompt_granted_move(entry, function() end)
                assert.are.equal("ally", seen_uid)
                assert.are.equal(3, seen_max)
            end
        )

        it(
            "forwards a nil max_inches (no second argument observably non-nil) for a grant that doesn't set one",
            function()
                local seen_uid, seen_max
                _G.Bridge.show_movement_range = function(uid, max_inches)
                    seen_uid, seen_max = uid, max_inches
                end
                State.add_test_unit({ unit_id = "ally", owner = "player2" })
                local entry = { unit_id = "ally", action = "move" }
                Phases._prompt_granted_move(entry, function() end)
                assert.are.equal("ally", seen_uid)
                assert.is_nil(seen_max)
            end
        )

        it("a valid destination calls execute_granted_move then continues and resets mode", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            local call = nil
            _G.Actions = {
                execute_granted_move = function(uid, dest, cb)
                    call = { uid = uid, dest = dest }
                    cb({ valid = true })
                end,
            }
            local entry = { unit_id = "ally", action = "move" }
            local continued = false
            Phases._prompt_granted_move(entry, function()
                continued = true
            end)
            State.resolve_decision({ destination = { 3, 1, 4 } })
            assert.is_not_nil(call)
            assert.are.equal("ally", call.uid)
            assert.are.same({ 3, 1, 4 }, call.dest)
            assert.is_true(continued)
            assert.is_nil(Phases._action_mode)
        end)

        -- Phase 2H-52: a slight SPD overshoot must be clamped (not rejected),
        -- matching normal moves. execute_granted_move receives the clamped dest.
        it("clamps a slight SPD overshoot before executing", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1", position = { 0, 1, 0 } })
            State.units["ally"].stats = { spd = 6 }
            _G.Combat = {
                effective_stat = function()
                    return 6
                end,
            }
            _G.Movement = {
                finite_xyz = stub_finite_xyz,
                validate_move = function()
                    return { valid = true }
                end,
                clamp_to_speed = function()
                    return { 6, 1, 0 }, true
                end,
            }
            local got
            _G.Actions = {
                execute_granted_move = function(_uid, dest, cb)
                    got = dest
                    cb({ valid = true })
                end,
            }
            local entry = { unit_id = "ally", action = "move" }
            Phases._prompt_granted_move(entry, function() end)
            State.resolve_decision({ destination = { 6.1, 1, 0 } })
            assert.are.same({ 6, 1, 0 }, got)
        end)

        -- Phase C Task 5 (C4 Relentless Surge): entry.max_inches passes
        -- through to _apply_move_clamps as a HARD cap instead of the
        -- SPD-based clamp exercised above. That sibling test (and every
        -- other test in this describe block) omits max_inches and already
        -- exercises _G.Movement.clamp_to_speed exclusively -- clamp_to_
        -- max_distance is undefined on the stub in this before_each, so a
        -- pass-through that accidentally forwarded a non-nil max_inches for
        -- those callers would error immediately. Together the two prove the
        -- pass-through is a pure opt-in: nil (every pre-existing caller)
        -- keeps the old path; a grant that sets it gets the hard cap.
        it("passes entry.max_inches through to _apply_move_clamps as a hard cap", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1", position = { 0, 1, 0 } })
            local seen_origin, seen_dest, seen_max
            _G.Movement = {
                finite_xyz = stub_finite_xyz,
                validate_move = function()
                    return { valid = true }
                end,
                clamp_to_max_distance = function(origin, dest, max_inches)
                    seen_origin, seen_dest, seen_max = origin, dest, max_inches
                    return { 3, 1, 0 }, true
                end,
            }
            local got
            _G.Actions = {
                execute_granted_move = function(_uid, dest, cb)
                    got = dest
                    cb({ valid = true })
                end,
            }
            local entry = { unit_id = "ally", action = "move", max_inches = 3 }
            Phases._prompt_granted_move(entry, function() end)
            State.resolve_decision({ destination = { 10, 1, 0 } })
            assert.are.same({ 0, 1, 0 }, seen_origin)
            assert.are.same({ 10, 1, 0 }, seen_dest)
            assert.are.equal(3, seen_max)
            assert.are.same({ 3, 1, 0 }, got, "execute_granted_move received the hard-clamped destination")
        end)

        it("an invalid destination re-prompts without executing or consuming", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            _G.Movement = {
                finite_xyz = stub_finite_xyz,
                validate_move = function()
                    return { valid = false, reason = "out of range" }
                end,
            }
            local executed = false
            _G.Actions = {
                execute_granted_move = function()
                    executed = true
                end,
            }
            local entry = { unit_id = "ally", action = "move" }
            local continued = false
            Phases._prompt_granted_move(entry, function()
                continued = true
            end)
            State.resolve_decision({ destination = { 99, 1, 99 } })
            assert.is_false(executed)
            assert.is_false(continued)
            -- Re-prompted: a fresh action_granted_move decision is pending.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_move", State.pending_decision.type)
        end)

        it("Decline marks the entry skipped, resets mode, and continues without executing", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            local executed = false
            _G.Actions = {
                execute_granted_move = function()
                    executed = true
                end,
            }
            local entry = { unit_id = "ally", action = "move" }
            local continued = false
            Phases._prompt_granted_move(entry, function()
                continued = true
            end)
            State.resolve_decision("decline")
            assert.is_true(entry.skipped)
            assert.is_false(executed)
            assert.is_true(continued)
            assert.is_nil(Phases._action_mode)
        end)

        it("skips and continues when the ally no longer exists", function()
            local entry = { unit_id = "ghost", action = "move" }
            local continued = false
            Phases._prompt_granted_move(entry, function()
                continued = true
            end)
            assert.is_true(entry.skipped)
            assert.is_true(continued)
            assert.is_nil(State.pending_decision)
        end)
    end)

    -- Phase 2H-52: Battle Cry attack-OR-move choice. The granting player gets
    -- a combined prompt — click an enemy to attack, OR drag the ally to move —
    -- routed to the correct execute API so a move still triggers retaliation
    -- (execute_granted_move), unlike the ap_action move branch.
    describe("_prompt_granted_choice", function()
        local saved_bridge, saved_combat, saved_movement, saved_actions
        before_each(function()
            State._decision_auto_resolver = nil
            saved_bridge = _G.Bridge
            saved_combat = _G.Combat
            saved_movement = _G.Movement
            saved_actions = _G.Actions
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function() end,
                show_movement_range = function() end,
            }
            -- Default: no valid attack target (move-only ally — the live bug case).
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = false }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }
            _G.Movement = {
                finite_xyz = stub_finite_xyz,
                validate_move = function()
                    return { valid = true }
                end,
            }
            Phases._action_mode = nil
        end)
        after_each(function()
            _G.Bridge = saved_bridge
            _G.Combat = saved_combat
            _G.Movement = saved_movement
            _G.Actions = saved_actions
            Phases._action_mode = nil
        end)

        it("surfaces action_granted_choose, enters granted_move mode, exposes targets + no_retaliation", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            _G.Combat.validate_melee_attack = function()
                return { valid = true }
            end
            local entry = { unit_id = "ally", action = "attack_or_move", no_retaliation = false }
            Phases._prompt_granted_choice(entry, function() end)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_choose", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal("ally", State.pending_decision.context.unit_id)
            assert.are.equal(1, #State.pending_decision.context.targets)
            assert.are.equal("granted_move", Phases._action_mode)
        end)

        it("offers the prompt even with no attack target (move-only ally)", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            local entry = { unit_id = "ally", action = "attack_or_move" }
            Phases._prompt_granted_choice(entry, function() end)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_choose", State.pending_decision.type)
            assert.are.equal(0, #State.pending_decision.context.targets)
            assert.are.equal("granted_move", Phases._action_mode)
        end)

        it("picking a target runs execute_granted_attack (entry.action set to attack) and continues", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            _G.Combat.validate_melee_attack = function()
                return { valid = true }
            end
            local call
            _G.Actions = {
                execute_granted_attack = function(uid, tid, atype, cb)
                    call = { uid = uid, tid = tid, atype = atype }
                    cb({ valid = true })
                end,
            }
            local entry = { unit_id = "ally", action = "attack_or_move" }
            local continued = false
            Phases._prompt_granted_choice(entry, function()
                continued = true
            end)
            State.resolve_decision({ target_id = "foe", attack_type = "melee" })
            assert.is_not_nil(call)
            assert.are.equal("ally", call.uid)
            assert.are.equal("foe", call.tid)
            assert.are.equal("attack", entry.action)
            assert.is_true(continued)
            assert.is_nil(Phases._action_mode)
        end)

        it("a valid destination runs execute_granted_move (entry.action set to move) and continues", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            local call
            _G.Actions = {
                execute_granted_move = function(uid, dest, cb)
                    call = { uid = uid, dest = dest }
                    cb({ valid = true })
                end,
            }
            local entry = { unit_id = "ally", action = "attack_or_move" }
            local continued = false
            Phases._prompt_granted_choice(entry, function()
                continued = true
            end)
            State.resolve_decision({ destination = { 3, 1, 4 } })
            assert.is_not_nil(call)
            assert.are.equal("ally", call.uid)
            assert.are.same({ 3, 1, 4 }, call.dest)
            assert.are.equal("move", entry.action)
            assert.is_true(continued)
            assert.is_nil(Phases._action_mode)
        end)

        it("clamps a slight SPD overshoot on the move option before executing", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1", position = { 0, 1, 0 } })
            State.units["ally"].stats = { spd = 6 }
            _G.Combat.effective_stat = function()
                return 6
            end
            _G.Movement.clamp_to_speed = function()
                return { 6, 1, 0 }, true
            end
            local got
            _G.Actions = {
                execute_granted_move = function(_uid, dest, cb)
                    got = dest
                    cb({ valid = true })
                end,
            }
            local entry = { unit_id = "ally", action = "attack_or_move" }
            Phases._prompt_granted_choice(entry, function() end)
            State.resolve_decision({ destination = { 6.1, 1, 0 } })
            assert.are.same({ 6, 1, 0 }, got)
        end)

        it("an invalid destination re-prompts without executing or consuming", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            _G.Movement.validate_move = function()
                return { valid = false, reason = "out of range" }
            end
            local executed = false
            _G.Actions = {
                execute_granted_move = function()
                    executed = true
                end,
            }
            local entry = { unit_id = "ally", action = "attack_or_move" }
            local continued = false
            Phases._prompt_granted_choice(entry, function()
                continued = true
            end)
            State.resolve_decision({ destination = { 99, 1, 99 } })
            assert.is_false(executed)
            assert.is_false(continued)
            -- Grant un-mutated; a fresh choice decision is pending.
            assert.are.equal("attack_or_move", entry.action)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_choose", State.pending_decision.type)
        end)

        it("Decline marks the entry skipped, resets mode, continues without executing", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            local executed = false
            _G.Actions = {
                execute_granted_attack = function()
                    executed = true
                end,
                execute_granted_move = function()
                    executed = true
                end,
            }
            local entry = { unit_id = "ally", action = "attack_or_move" }
            local continued = false
            Phases._prompt_granted_choice(entry, function()
                continued = true
            end)
            State.resolve_decision("decline")
            assert.is_true(entry.skipped)
            assert.is_false(executed)
            assert.is_true(continued)
            assert.is_nil(Phases._action_mode)
        end)

        it("skips and continues when the ally no longer exists", function()
            local entry = { unit_id = "ghost", action = "attack_or_move" }
            local continued = false
            Phases._prompt_granted_choice(entry, function()
                continued = true
            end)
            assert.is_true(entry.skipped)
            assert.is_true(continued)
            assert.is_nil(State.pending_decision)
        end)

        -- =========================================================
        -- 2026-08-06 hardening sweep, Site 2. This prompt is the Battle Cry
        -- half of the granted-action drain (the only producer of the
        -- "attack_or_move" action string is the Battle Cry resolver,
        -- effects/skills.lua:283-304), and it was the last of the four
        -- granted-prompt helpers still carrying BOTH pre-hardening defects
        -- its siblings already fixed:
        --   A: _get_valid_attack_targets + both Bridge painters ran BARE
        --      before State.set_pending_decision. A fault meant NO decision
        --      object ever existed, so neither `callback` nor any on_refused
        --      could fire, `continue` (the sole route to _drain_granted_
        --      actions' after_fn) never ran, the entry stayed neither
        --      .consumed nor .skipped (a later re-drain re-picks it), and
        --      Phases._action_mode stayed stuck at "granted_move" so
        --      subsequent standee drags kept misrouting.
        --   B: no on_refused (G1), so a render failure of
        --      UI_Decision._show_action_granted_choose stranded the drain in
        --      exactly the same way.
        -- Shape copied from _run_granted_ap_action (phases.lua:3862, prompt :3915),
        -- not _prompt_granted_move: this prompt PAINTS unit buttons, so the
        -- refusal path must clear them or live red Target buttons are left on
        -- the board with no decision behind them.
        -- =========================================================
        it(
            "on_refused mirrors decline exactly: clears the painted buttons, clears granted_move mode, "
                .. "marks the entry skipped (grant not consumed) and calls continue()",
            function()
                State.add_test_unit({ unit_id = "ally", owner = "player1" })
                local cleared = 0
                _G.Bridge.clear_unit_buttons = function()
                    cleared = cleared + 1
                end
                local entry = { unit_id = "ally", action = "attack_or_move" }
                local continued = 0
                Phases._prompt_granted_choice(entry, function()
                    continued = continued + 1
                end)
                assert.are.equal("granted_move", Phases._action_mode)

                local on_refused = State.pending_decision.on_refused
                assert.is_not_nil(
                    on_refused,
                    "must have on_refused (G1) -- a render failure must not strand the drain's after_fn"
                )
                on_refused()

                assert.are.equal(1, continued, "continue() must run exactly once so the drain can advance")
                assert.is_true(entry.skipped, "the grant is not consumed -- same as a real Decline")
                assert.are.equal("attack_or_move", entry.action, "declining never commits a sub-type")
                assert.is_nil(Phases._action_mode, "granted_move mode is cleared, same as a real Decline")
                assert.are.equal(1, cleared, "the red Target buttons this prompt painted must not outlive it")
            end
        )

        it(
            "still raises action_granted_choose (the sole route back to continue) when "
                .. "Bridge.show_movement_range faults before set_pending_decision",
            function()
                State.add_test_unit({ unit_id = "ally", owner = "player1" })
                _G.Bridge.show_movement_range = function()
                    error("simulated Bridge fault")
                end
                local entry = { unit_id = "ally", action = "attack_or_move" }
                local continued = false
                assert.has_no.errors(function()
                    Phases._prompt_granted_choice(entry, function()
                        continued = true
                    end)
                end)
                assert.are.equal(
                    "action_granted_choose",
                    State.pending_decision and State.pending_decision.type,
                    "the decision must still be raised despite the fault"
                )
                assert.is_false(continued, "not yet -- the decision is pending, waiting on the player")
                -- Prove the chain is genuinely intact, not merely that some
                -- decision object exists.
                State.pending_decision.on_refused()
                assert.is_true(continued, "on_refused resolved the decision this fault could have stranded")
            end
        )

        it(
            "still raises action_granted_choose when Bridge.show_attack_target_buttons faults, keeping "
                .. "the targets it failed to paint on the decision context",
            function()
                State.add_test_unit({ unit_id = "ally", owner = "player1" })
                State.add_test_unit({ unit_id = "foe", owner = "player2" })
                _G.Combat.validate_melee_attack = function()
                    return { valid = true }
                end
                _G.Bridge.show_attack_target_buttons = function()
                    error("simulated Bridge fault")
                end
                local entry = { unit_id = "ally", action = "attack_or_move" }
                local continued = false
                assert.has_no.errors(function()
                    Phases._prompt_granted_choice(entry, function()
                        continued = true
                    end)
                end)
                assert.are.equal("action_granted_choose", State.pending_decision and State.pending_decision.type)
                assert.are.equal(1, #State.pending_decision.context.targets)
                State.pending_decision.on_refused()
                assert.is_true(continued)
            end
        )

        it("on_refused still reaches continue() when Bridge.clear_unit_buttons itself faults", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            _G.Bridge.clear_unit_buttons = function()
                error("simulated Bridge fault")
            end
            local entry = { unit_id = "ally", action = "attack_or_move" }
            local continued = 0
            Phases._prompt_granted_choice(entry, function()
                continued = continued + 1
            end)
            assert.has_no.errors(function()
                State.pending_decision.on_refused()
            end)
            assert.are.equal(1, continued, "the button clear sits between on_refused's entry and continue()")
            assert.is_true(entry.skipped)
            assert.is_nil(Phases._action_mode)
        end)

        it(
            "still raises action_granted_choose (targets degraded to none, move half intact) when "
                .. "_get_valid_attack_targets faults",
            function()
                State.add_test_unit({ unit_id = "ally", owner = "player1" })
                State.add_test_unit({ unit_id = "foe", owner = "player2" })
                -- _get_valid_attack_targets walks State.units through
                -- Combat.validate_*_attack (LoS / standee reads) -- the live
                -- fault class this degradation exists for.
                _G.Combat.validate_melee_attack = function()
                    error("simulated LoS fault")
                end
                local entry = { unit_id = "ally", action = "attack_or_move" }
                local continued = false
                assert.has_no.errors(function()
                    Phases._prompt_granted_choice(entry, function()
                        continued = true
                    end)
                end)
                assert.are.equal("action_granted_choose", State.pending_decision and State.pending_decision.type)
                assert.are.equal(0, #State.pending_decision.context.targets, "degraded, not stranded")
                State.pending_decision.on_refused()
                assert.is_true(continued)
            end
        )
    end)

    -- Phase 2H-52: a grant_attack spell (Valorous Command) must not offer an
    -- ally that can't attack anyone — the grant would drain to an auto-skip and
    -- waste the spell. def.requires_attack_target gates the painted targets.
    describe("_get_valid_spell_targets requires_attack_target", function()
        local saved_combat
        local function has_target(list, uid)
            for _, t in ipairs(list) do
                if t.unit_id == uid then
                    return true
                end
            end
            return false
        end
        before_each(function()
            saved_combat = _G.Combat
            State.add_test_unit({ unit_id = "ally_arm", owner = "player1" })
            State.add_test_unit({ unit_id = "ally_idle", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            -- Only ally_arm has a valid melee target; ally_idle can't attack.
            _G.Combat = {
                validate_melee_attack = function(uid)
                    return { valid = uid == "ally_arm" }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }
        end)
        after_each(function()
            _G.Combat = saved_combat
        end)

        it("excludes an ally with no valid attack target when requires_attack_target", function()
            local def = { target_filter = "allies", requires_attack_target = true }
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_true(has_target(targets, "ally_arm"))
            assert.is_false(has_target(targets, "ally_idle"))
        end)

        it("includes all allies when requires_attack_target is unset (e.g. grant_move)", function()
            local def = { target_filter = "allies" }
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_true(has_target(targets, "ally_arm"))
            assert.is_true(has_target(targets, "ally_idle"))
        end)
    end)

    -- 2026-08-06 (Stage 3 owed item): Spells.passes_faction_filter and
    -- Spells.passes_rank_filter had ZERO callers, so Mend the Dead's "A Fallen
    -- ally" and Dark Bindings' "a basic enemy" restrictions were unenforced in
    -- play -- the picker offered every ally / every enemy. Stage 3 corrected
    -- the faction predicate (it had substring-matched card.faction, selecting
    -- all 36 "Legion of the Fallen" cards instead of the 10 carrying the
    -- Fallen SUBTYPE), but a correct predicate nothing calls changes nothing.
    -- These specs drive the real defs out of Spells.DEFINITIONS against real
    -- CARD_DB cards, so a regression in either the predicate or the wiring
    -- shows up here.
    --
    -- Deliberately NOT covered here: Spell Immunity. game_rules.md:530 --
    -- "spells CAN still target a unit with Spell Immunity (targeting !=
    -- affecting)" -- makes immunity a resolution-time opt-out, not a
    -- targeting filter. faction_filter/rank_filter are legality filters and
    -- do belong in target validation.
    describe("_get_valid_spell_targets faction_filter / rank_filter", function()
        require("cards") -- CARD_DB: both predicates read rank / subtypes
        require("effects.registry") -- EffectRegistry.card_has_subtype
        require("effects.spells") -- Spells.DEFINITIONS + the two predicates

        local function has_target(list, uid)
            for _, t in ipairs(list) do
                if t.unit_id == uid then
                    return true
                end
            end
            return false
        end

        before_each(function()
            -- Real CARD_DB cards chosen so each fixture is decisive for one
            -- filter and the OPPOSITE answer for the other -- that crossing is
            -- what proves the two filters are independent rather than one
            -- accidental faction test:
            --   Dead-at-Arms          basic  + Fallen  -> passes both
            --   Disciple of Anush-Vah basic  + {Human} -> basic, NOT Fallen
            --   Fleshripper           elite  + Fallen  -> Fallen, NOT basic
            --   Thrice Murdered       rank "unique" (S35 item 6 data truthing;
            --                         was rank-nil before) + Fallen
            State.add_test_unit({ unit_id = "fallen_ally", owner = "player1", card_name = "Dead-at-Arms" })
            State.add_test_unit({ unit_id = "human_ally", owner = "player1", card_name = "Disciple of Anush-Vah" })
            State.add_test_unit({ unit_id = "elite_fallen_ally", owner = "player1", card_name = "Fleshripper" })
            State.add_test_unit({ unit_id = "unique_fallen_ally", owner = "player1", card_name = "Thrice Murdered" })
            State.add_test_unit({ unit_id = "basic_foe", owner = "player2", card_name = "Dead-at-Arms" })
            State.add_test_unit({ unit_id = "elite_foe", owner = "player2", card_name = "Fleshripper" })
            State.add_test_unit({ unit_id = "unique_foe", owner = "player2", card_name = "Thrice Murdered" })
        end)

        it("Mend the Dead offers a Fallen-subtype ally", function()
            local def = Spells.DEFINITIONS["Mend the Dead"]
            assert.are.equal("Fallen", def.faction_filter, "fixture guard: the def still carries the filter")
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_true(has_target(targets, "fallen_ally"))
            assert.is_true(has_target(targets, "elite_fallen_ally"), "rank is irrelevant to a faction_filter")
        end)

        it("Mend the Dead EXCLUDES a Legion ally without the Fallen subtype", function()
            -- The decisive negative. Disciple of Anush-Vah is faction "Legion
            -- of the Fallen" with subtypes {"Human"} -- the exact card the old
            -- substring predicate wrongly admitted, and the exact card the
            -- unwired picker still offered.
            local def = Spells.DEFINITIONS["Mend the Dead"]
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_false(has_target(targets, "human_ally"))
        end)

        it("Mend the Dead never offers enemies (target_filter still applies first)", function()
            local def = Spells.DEFINITIONS["Mend the Dead"]
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_false(has_target(targets, "basic_foe"))
        end)

        it("Healing Light (no faction_filter) still offers every ally", function()
            -- Regression guard: the wiring must not leak onto unfiltered defs.
            local def = Spells.DEFINITIONS["Healing Light"]
            assert.is_nil(def.faction_filter)
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_true(has_target(targets, "fallen_ally"))
            assert.is_true(has_target(targets, "human_ally"))
        end)

        it("Dark Bindings offers a basic enemy", function()
            local def = Spells.DEFINITIONS["Dark Bindings"]
            assert.are.equal("basic", def.rank_filter, "fixture guard: the def still carries the filter")
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_true(has_target(targets, "basic_foe"))
        end)

        it("Dark Bindings EXCLUDES an elite enemy", function()
            local def = Spells.DEFINITIONS["Dark Bindings"]
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_false(has_target(targets, "elite_foe"))
        end)

        it("Dark Bindings EXCLUDES a Unique enemy, whose card carries rank 'unique'", function()
            -- 12 of the unit cards are "Unique" (3 per faction). Before S35
            -- item 6 they carried no `rank` field at all and this spec pinned
            -- rank-nil, "because a future 'default the rank' data fix would
            -- silently make Unique units bindable". That data fix landed —
            -- Unique IS a rank (game_rules.md:47-52, Config.RANK_ORDER
            -- unique=3) and the cards now carry it — and the pin's intent
            -- survives it: `card.rank == "basic"` is false for "unique", so
            -- Unique units stay out of reach of "Exhaust a basic enemy",
            -- now by rank instead of by accident.
            local def = Spells.DEFINITIONS["Dark Bindings"]
            assert.are.equal("unique", CARD_DB["Thrice Murdered"].rank)
            local targets = Phases._get_valid_spell_targets("player1", def)
            assert.is_false(has_target(targets, "unique_foe"))
        end)

        it("excludes a unit whose card_name is not in CARD_DB", function()
            -- Both predicates return false when the card can't be resolved.
            -- Worth pinning: State.add_test_unit's default card_name ("Test
            -- Unit") is not a real card, so every fixture for a filtered spell
            -- must name a real one or it will silently vanish from the picker.
            State.add_test_unit({ unit_id = "phantom_ally", owner = "player1" })
            assert.is_nil(CARD_DB["Test Unit"])
            local targets = Phases._get_valid_spell_targets("player1", Spells.DEFINITIONS["Mend the Dead"])
            assert.is_false(has_target(targets, "phantom_ally"))
            assert.is_true(
                has_target(
                    Phases._get_valid_spell_targets("player1", Spells.DEFINITIONS["Healing Light"]),
                    "phantom_ally"
                ),
                "an unfiltered spell must still offer it"
            )
        end)

        it("paints only the legal targets on the picker the player actually sees", function()
            -- End-to-end through _prompt_spell_target: it is the painted
            -- buttons / decision context, not the raw helper, that decides
            -- what a player can click.
            Phases._prompt_spell_target("player1", "Mend the Dead", Spells.DEFINITIONS["Mend the Dead"])
            local ctx = State.pending_decision and State.pending_decision.context
            assert.is_not_nil(ctx, "expected the spell-target picker to be raised")
            assert.is_true(has_target(ctx.valid_targets, "fallen_ally"))
            assert.is_false(has_target(ctx.valid_targets, "human_ally"))
        end)
    end)

    -- Phase 2H-52: shared pre-validation clamp pipeline used by normal AND
    -- granted moves (SPD overshoot clamp + base-overlap nudge).
    describe("_apply_move_clamps", function()
        local saved_combat, saved_movement, saved_bridge
        before_each(function()
            saved_combat = _G.Combat
            saved_movement = _G.Movement
            saved_bridge = _G.Bridge
            State.add_test_unit({ unit_id = "u", owner = "player1", position = { 0, 1, 0 } })
            State.units["u"].stats = { spd = 6 }
            _G.Combat = {
                effective_stat = function()
                    return 6
                end,
            }
            _G.Movement = {
                clamp_to_speed = function()
                    return { 6, 1, 0 }, true
                end,
            }
            _G.Bridge = {}
        end)
        after_each(function()
            _G.Combat = saved_combat
            _G.Movement = saved_movement
            _G.Bridge = saved_bridge
        end)

        it("clamps a slight SPD overshoot onto the radius", function()
            local dest = Phases._apply_move_clamps("u", { 6.1, 1, 0 })
            assert.are.same({ 6, 1, 0 }, dest)
        end)

        it("returns nil when a base overlap is too large to nudge", function()
            _G.Bridge.clamp_to_no_overlap = function()
                return nil, false
            end
            local dest = Phases._apply_move_clamps("u", { 3, 1, 0 })
            assert.is_nil(dest)
        end)

        it("applies a base-overlap nudge to the destination", function()
            _G.Bridge.clamp_to_no_overlap = function()
                return { 4, 1, 0 }, true
            end
            _G.Movement.clamp_to_speed = function(_o, d)
                return d, false
            end
            Phases._snap_standee_to = Phases._snap_standee_to or function() end
            local dest = Phases._apply_move_clamps("u", { 3.9, 1, 0 })
            assert.are.same({ 4, 1, 0 }, dest)
        end)

        -- Task B3 piece 3: passing max_inches swaps the SPD-clamp path for a
        -- hard Movement.clamp_to_max_distance cap (Phase C "moves up to N
        -- inches" grants have no unit SPD stat to clamp against).
        describe("with max_inches (Task B3 piece 3)", function()
            -- Finding 9 (2026-08-05 whole-branch review): the max_inches
            -- branch used to be an `elseif` against the SPD-clamp branch, so
            -- a grant with a max_inches cap skipped the SPD-overshoot edge
            -- fixup entirely, even when the unit's own SPD (not max_inches)
            -- was the binding limit. Both clamps must compose in sequence:
            -- max_inches caps the hard ceiling first, then the SPD fixup
            -- still runs against whatever that leaves.
            it("applies the max_inches hard clamp AND still runs the SPD clamp afterward", function()
                local speed_clamp_seen_dest, speed_clamp_seen_spd
                _G.Movement.clamp_to_speed = function(_o, d, eff_spd)
                    speed_clamp_seen_dest, speed_clamp_seen_spd = d, eff_spd
                    return d, false -- already within the SPD circle -- no further clamp
                end
                local seen_origin, seen_dest, seen_max
                _G.Movement.clamp_to_max_distance = function(origin, dest, max_inches)
                    seen_origin, seen_dest, seen_max = origin, dest, max_inches
                    return { 3, 1, 0 }, true
                end

                local dest = Phases._apply_move_clamps("u", { 10, 1, 0 }, 3)

                assert.are.same({ 3, 1, 0 }, dest)
                assert.are.same({ 0, 1, 0 }, seen_origin)
                assert.are.same({ 10, 1, 0 }, seen_dest)
                assert.are.equal(3, seen_max)
                assert.are.same(
                    { 3, 1, 0 },
                    speed_clamp_seen_dest,
                    "SPD clamp must run on the max_inches-clamped destination, not skip entirely"
                )
                assert.are.equal(6, speed_clamp_seen_spd)
            end)

            it(
                "nudges a near-miss SPD overshoot onto the unit's OWN (smaller) circle even under a "
                    .. 'larger max_inches grant cap (a SPD-2 unit granted 3" and dropped at 2.05" must '
                    .. 'still get the edge-drop fixup, not just pass the 3" hard cap untouched)',
                function()
                    State.units["u"].stats = { spd = 2 }
                    _G.Combat.effective_stat = function()
                        return 2
                    end
                    _G.Movement.clamp_to_max_distance = function(_origin, dest, _max)
                        -- 2.05" is within the 3" grant cap -- the hard clamp
                        -- does not touch it.
                        return dest, false
                    end
                    local seen_dest, seen_spd
                    _G.Movement.clamp_to_speed = function(_origin, dest, eff_spd)
                        seen_dest, seen_spd = dest, eff_spd
                        return { 2, 1, 0 }, true
                    end

                    local dest = Phases._apply_move_clamps("u", { 2.05, 1, 0 }, 3)

                    assert.are.same(
                        { 2.05, 1, 0 },
                        seen_dest,
                        "SPD clamp must still see the drop -- max_inches didn't already touch it"
                    )
                    assert.are.equal(2, seen_spd)
                    assert.are.same({ 2, 1, 0 }, dest, "final destination is nudged onto the unit's own SPD circle")
                end
            )

            it("still applies the base-overlap nudge after the hard max_inches clamp", function()
                _G.Movement.clamp_to_max_distance = function()
                    return { 3, 1, 0 }, true
                end
                _G.Movement.clamp_to_speed = function(_o, d)
                    return d, false
                end
                local received_position
                _G.Bridge.clamp_to_no_overlap = function(position)
                    received_position = position
                    return { 3.5, 1, 0 }, true
                end
                Phases._snap_standee_to = Phases._snap_standee_to or function() end

                local dest = Phases._apply_move_clamps("u", { 10, 1, 0 }, 3)

                -- The overlap nudge must run on the HARD-clamped position, not
                -- the raw requested destination — proves the two clamps
                -- compose in order rather than the nudge racing ahead of the
                -- max_inches cap.
                assert.are.same({ 3, 1, 0 }, received_position)
                assert.are.same({ 3.5, 1, 0 }, dest)
            end)

            it("omitting max_inches preserves the exact pre-existing 2-arg call shape", function()
                -- Regression guard: every pre-B3 caller invokes this with
                -- exactly (uid, dest) — confirms the new 3rd parameter is
                -- optional and doesn't disturb that shape.
                local dest = Phases._apply_move_clamps("u", { 6.1, 1, 0 })
                assert.are.same({ 6, 1, 0 }, dest)
            end)
        end)
    end)

    -- Phase 2H-51 T5: granted AP_ACTION sub-activation (Adrenaline /
    -- Unstoppable Rush). Loops a small AP budget over attack/move sub-actions.
    describe("_run_granted_ap_action", function()
        -- The skill examples below reach the S50 V1 ownership gate
        -- (EffectRegistry.has_skill, fail-closed when the registry is
        -- missing). busted runs a describe body when the runner REACHES it,
        -- and under --shuffle a sibling describe that requires the registry
        -- can run after this one -- seed 16 left _G.EffectRegistry nil here
        -- and 7 examples read "unit lacks skill". Require it ourselves.
        require("effects.registry")
        local saved_bridge, saved_actions, saved_combat, saved_movement, saved_apskills
        -- S50 CA-11: captured at describe-body (load) time, while _G.APSkills
        -- is still the real module, so the skill stubs below can carry the
        -- REAL grant exclusion instead of an invented one.
        local real_grant_refusal = APSkills.grant_refusal
        before_each(function()
            State._decision_auto_resolver = nil
            saved_bridge = _G.Bridge
            saved_actions = _G.Actions
            saved_combat = _G.Combat
            saved_movement = _G.Movement
            saved_apskills = _G.APSkills
            -- Start clean: the attack/move tests predate skill grants and must
            -- not invoke a real APSkills leaked in from another spec (whose
            -- get_grantable_skills would reach for an unloaded EffectRegistry).
            -- Skill tests install their own _G.APSkills stub.
            _G.APSkills = nil
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function() end,
                show_movement_range = function() end,
                hide_movement_range = function() end,
            }
            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }
            _G.Movement = {
                finite_xyz = stub_finite_xyz,
                validate_move = function()
                    return { valid = true }
                end,
            }
            Phases._action_mode = nil
        end)
        after_each(function()
            _G.Bridge = saved_bridge
            _G.Actions = saved_actions
            _G.Combat = saved_combat
            _G.Movement = saved_movement
            _G.APSkills = saved_apskills
            Phases._action_mode = nil
        end)

        it("surfaces action_granted_ap_choose exposing the live ap_budget", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            Phases._run_granted_ap_action(entry, function() end)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal(2, State.pending_decision.context.ap_budget)
            assert.are.equal("granted_ap_move", Phases._action_mode)
        end)

        it("ends after ONE attack sub-action even with budget left (one action up to 2AP)", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            local exec_count = 0
            _G.Actions = {
                -- Mirror real execute_granted_ap_action: a successful sub-action
                -- consumes the single grant, even with budget remaining.
                execute_granted_ap_action = function(_uid, _sub, _params, cb)
                    exec_count = exec_count + 1
                    entry.ap_budget = entry.ap_budget - 1
                    entry.consumed = true
                    cb({ valid = true })
                end,
            }
            local continued = 0
            Phases._run_granted_ap_action(entry, function()
                continued = continued + 1
            end)
            -- One sub-action ends the sub-activation; no second prompt even though
            -- 1 AP of budget is left.
            State.resolve_decision({ target_id = "foe", attack_type = "melee" })
            assert.are.equal(1, exec_count)
            assert.are.equal(1, continued)
            assert.is_nil(Phases._action_mode)
            assert.are_not.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        end)

        it("re-prompts when a sub-action is rejected (execute leaves the grant unconsumed)", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            local exec_count = 0
            _G.Actions = {
                -- A rejected sub-action refunds + leaves consumed false (as real
                -- execute does for an invalid attack/move/skill).
                execute_granted_ap_action = function(_uid, _sub, _params, cb)
                    exec_count = exec_count + 1
                    cb({ valid = false, reason = "no target" })
                end,
            }
            Phases._run_granted_ap_action(entry, function() end)
            State.resolve_decision({ target_id = "foe", attack_type = "melee" })
            -- Grant still alive → looped back to the sub-activation.
            assert.are.equal(1, exec_count)
            assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
            assert.are.equal(2, State.pending_decision.context.ap_budget)
        end)

        it("End early marks the entry skipped with budget remaining and stops without executing", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            local executed = false
            _G.Actions = {
                execute_granted_ap_action = function()
                    executed = true
                end,
            }
            local continued = false
            Phases._run_granted_ap_action(entry, function()
                continued = true
            end)
            State.resolve_decision("end_granted")
            assert.is_true(entry.skipped)
            assert.are.equal(2, entry.ap_budget)
            assert.is_false(executed)
            assert.is_true(continued)
            assert.is_nil(Phases._action_mode)
        end)

        it("a move sub-action validates then runs execute_granted_ap_action", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 1 }
            local call = nil
            _G.Actions = {
                execute_granted_ap_action = function(uid, sub, params, cb)
                    call = { uid = uid, sub = sub, params = params }
                    entry.ap_budget = 0
                    entry.consumed = true
                    cb({ valid = true })
                end,
            }
            Phases._run_granted_ap_action(entry, function() end)
            State.resolve_decision({ destination = { 2, 1, 2 } })
            assert.is_not_nil(call)
            assert.are.equal("move", call.sub)
            assert.are.same({ 2, 1, 2 }, call.params.destination)
        end)

        it("terminates the loop when the ally is defeated mid-sub-action", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            _G.Actions = {
                execute_granted_ap_action = function(_uid, _sub, _params, cb)
                    -- Simulate the ally dying during the sub-action.
                    State.units["ally"] = nil
                    entry.ap_budget = entry.ap_budget - 1
                    cb({ valid = true })
                end,
            }
            local continued = false
            Phases._run_granted_ap_action(entry, function()
                continued = true
            end)
            State.resolve_decision({ target_id = "foe", attack_type = "melee" })
            assert.is_true(continued)
            -- No fresh prompt for the dead ally.
            assert.are_not.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
            assert.is_nil(Phases._action_mode)
        end)

        it("never touches current_activation.ap (budget lives in the grant entry)", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "foe", owner = "player2" })
            State.current_activation = { unit_id = "atk", ap = 2, granted_actions = {} }
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            _G.Actions = {
                execute_granted_ap_action = function(_uid, _sub, _params, cb)
                    entry.ap_budget = entry.ap_budget - 1
                    entry.consumed = true
                    cb({ valid = true })
                end,
            }
            Phases._run_granted_ap_action(entry, function() end)
            State.resolve_decision({ target_id = "foe", attack_type = "melee" })
            assert.are.equal(2, State.current_activation.ap)
        end)

        -- Phase 2H-53: skill use inside the sub-activation.
        it("exposes available_skills (grantable) on the choose context", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            _G.APSkills = {
                DEFINITIONS = { Sweep = { ap_cost = 1, effect = "sweep" } },
                get_grantable_skills = function(_uid, _budget)
                    return { { skill_name = "Sweep", level = 1, ap_cost = 1 } }
                end,
            }
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 1 }
            Phases._run_granted_ap_action(entry, function() end)
            local avail = State.pending_decision.context.available_skills
            assert.is_not_nil(avail)
            assert.are.equal(1, #avail)
            assert.are.equal("Sweep", avail[1].skill_name)
        end)

        -- S50 CA-11: this example used Spell Focus as its target-less skill.
        -- Spell Focus is EXCLUDED from grants (spell_focus effect) -- hidden from
        -- the offer and, since S50, refused on answer too -- so it now pins the
        -- refusal instead. No REAL DEFINITIONS entry that a grant accepts is
        -- target-less today (every accepted one has a target_filter or a
        -- melee/ranged combat effect), so the direct-execute branch is pinned
        -- by the next example with an explicitly SYNTHETIC def.
        it("an excluded skill answer (Spell Focus) is refused and never reaches the door", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            local executed = false
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            _G.APSkills = {
                DEFINITIONS = { ["Spell Focus"] = { ap_cost = 1, effect = "spell_focus" } },
                get_grantable_skills = function()
                    return {}
                end,
                grant_refusal = real_grant_refusal,
            }
            _G.Actions = {
                execute_granted_ap_action = function()
                    executed = true
                end,
            }
            local continued = false
            Phases._run_granted_ap_action(entry, function()
                continued = true
            end)
            State.resolve_decision({ action = "skill", skill_name = "Spell Focus" })
            assert.is_false(executed)
            assert.is_false(continued)
            assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
            assert.are.equal(2, entry.ap_budget)
            assert.is_falsy(entry.consumed)
        end)

        it("a no-target skill executes then ends the sub-activation (one action)", function()
            -- S50 fix round (V1): the answer side now refuses a skill the ally
            -- does not OWN (production requires ownership), so the ally owns it.
            State.add_test_unit({
                unit_id = "ally",
                owner = "player1",
                skills = { { name = "Synthetic No-Target", level = 1 } },
            })
            local call = nil
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            -- SYNTHETIC def (S50): no real grant-accepted skill is target-less
            -- (Spell Focus, which stood in here, is excluded from grants). The
            -- branch is still production code, so it keeps its cover.
            _G.APSkills = {
                DEFINITIONS = { ["Synthetic No-Target"] = { ap_cost = 1, effect = "synthetic_no_target" } },
                get_grantable_skills = function()
                    return { { skill_name = "Synthetic No-Target", level = 1, ap_cost = 1 } }
                end,
                grant_refusal = real_grant_refusal,
            }
            _G.Actions = {
                execute_granted_ap_action = function(uid, sub, params, cb)
                    call = { uid = uid, sub = sub, params = params }
                    entry.ap_budget = entry.ap_budget - 1
                    entry.consumed = true
                    cb({ valid = true })
                end,
            }
            local continued = false
            Phases._run_granted_ap_action(entry, function()
                continued = true
            end)
            State.resolve_decision({ action = "skill", skill_name = "Synthetic No-Target" })
            assert.is_not_nil(call)
            assert.are.equal("skill", call.sub)
            assert.are.equal("Synthetic No-Target", call.params.skill_name)
            assert.are.same({}, call.params.targets)
            -- One ability ends the grant even with 1 AP of budget left.
            assert.is_true(continued)
            assert.is_nil(Phases._action_mode)
        end)

        it("a budget-exhausting (no-target) skill auto-ends the sub-activation", function()
            -- S50 fix round (V1): the ally must own the skill it answers.
            State.add_test_unit({
                unit_id = "ally",
                owner = "player1",
                skills = { { name = "Synthetic Two AP", level = 1 } },
            })
            _G.APSkills = {
                -- SYNTHETIC def (S50): this used to stub Necromancy WITHOUT its
                -- real target_filter = "necromancy" -- an invented fixture. The
                -- real Necromancy is a picker skill and is refused inside a grant
                -- (spec/s50_ca11_ca12_spec.lua); no real grant-accepted skill is
                -- target-less, so a labelled synthetic 2 AP def keeps the branch.
                DEFINITIONS = { ["Synthetic Two AP"] = { ap_cost = 2, effect = "synthetic_two_ap" } },
                get_grantable_skills = function()
                    return { { skill_name = "Synthetic Two AP", level = 1, ap_cost = 2 } }
                end,
                grant_refusal = real_grant_refusal,
            }
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            _G.Actions = {
                execute_granted_ap_action = function(_uid, _sub, _params, cb)
                    entry.ap_budget = 0
                    entry.consumed = true
                    cb({ valid = true })
                end,
            }
            local continued = false
            Phases._run_granted_ap_action(entry, function()
                continued = true
            end)
            State.resolve_decision({ action = "skill", skill_name = "Synthetic Two AP" })
            assert.is_true(continued)
            assert.is_nil(Phases._action_mode)
        end)

        it("a target skill opens action_granted_ap_skill_target; a target click executes + ends", function()
            -- S50 fix round (V1): the ally must own the skill it answers.
            State.add_test_unit({ unit_id = "ally", owner = "player1", skills = { { name = "Heal", level = 1 } } })
            State.add_test_unit({ unit_id = "wounded", owner = "player1", position = { 0, 1, 2 } })
            local call = nil
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            _G.APSkills = {
                DEFINITIONS = { Heal = { ap_cost = 1, effect = "heal_ally", target_filter = "allies" } },
                -- S50 CA-11: the answer side asks the one owner of the grant
                -- exclusion; the REAL rule, not a stub (it accepts Heal).
                grant_refusal = real_grant_refusal,
                get_grantable_skills = function()
                    return { { skill_name = "Heal", level = 1, ap_cost = 1 } }
                end,
                is_valid_target = function(_uid, _skill, tid)
                    return tid == "wounded"
                end,
            }
            _G.Actions = {
                execute_granted_ap_action = function(uid, sub, params, cb)
                    call = { uid = uid, sub = sub, params = params }
                    entry.ap_budget = entry.ap_budget - 1
                    entry.consumed = true
                    cb({ valid = true })
                end,
            }
            local continued = false
            Phases._run_granted_ap_action(entry, function()
                continued = true
            end)
            State.resolve_decision({ action = "skill", skill_name = "Heal" })
            assert.are.equal("action_granted_ap_skill_target", State.pending_decision.type)
            assert.are.equal("Heal", State.pending_decision.context.skill_name)
            -- Target click resolves through the picker.
            State.resolve_decision({ target_id = "wounded" })
            assert.is_not_nil(call)
            assert.are.equal("skill", call.sub)
            assert.are.same({ "wounded" }, call.params.targets)
            -- One ability ends the grant even with 1 AP of budget left.
            assert.is_true(continued)
        end)

        it("cancelling the skill target picker re-prompts the sub-activation with no AP spent", function()
            -- S50 fix round (V1): the ally must own the skill it answers.
            State.add_test_unit({ unit_id = "ally", owner = "player1", skills = { { name = "Heal", level = 1 } } })
            State.add_test_unit({ unit_id = "wounded", owner = "player1", position = { 0, 1, 2 } })
            local executed = false
            _G.APSkills = {
                DEFINITIONS = { Heal = { ap_cost = 1, effect = "heal_ally", target_filter = "allies" } },
                -- S50 CA-11: the answer side asks the one owner of the grant
                -- exclusion; the REAL rule, not a stub (it accepts Heal).
                grant_refusal = real_grant_refusal,
                get_grantable_skills = function()
                    return { { skill_name = "Heal", level = 1, ap_cost = 1 } }
                end,
                is_valid_target = function(_uid, _skill, tid)
                    return tid == "wounded"
                end,
            }
            _G.Actions = {
                execute_granted_ap_action = function()
                    executed = true
                end,
            }
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            Phases._run_granted_ap_action(entry, function() end)
            State.resolve_decision({ action = "skill", skill_name = "Heal" })
            assert.are.equal("action_granted_ap_skill_target", State.pending_decision.type)
            State.resolve_decision("cancel")
            assert.is_false(executed)
            assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
            assert.are.equal(2, State.pending_decision.context.ap_budget)
        end)

        -- Finding 3 (2026-08-05 whole-branch review): everything between
        -- entering step() and State.set_pending_decision touches live TTS
        -- userdata (_get_valid_attack_targets, both Bridge calls). Last Wail
        -- depends on THIS decision always being raised -- `continue` (its
        -- sole route back to `finish`/`done()`) only exists once the
        -- decision resolves. A fault in any of them must not skip
        -- set_pending_decision, or the whole drain strands with nothing
        -- printed.
        it(
            "still raises action_granted_ap_choose (the sole route back to continue) even when "
                .. "_get_valid_attack_targets faults before set_pending_decision",
            function()
                State.add_test_unit({ unit_id = "ally", owner = "player1" })
                local saved_targets_fn = Phases._get_valid_attack_targets
                Phases._get_valid_attack_targets = function()
                    error("simulated fault touching live TTS state")
                end
                local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
                local continued = false
                Phases._run_granted_ap_action(entry, function()
                    continued = true
                end)
                Phases._get_valid_attack_targets = saved_targets_fn

                assert.are.equal(
                    "action_granted_ap_choose",
                    State.pending_decision and State.pending_decision.type,
                    "the decision must still be raised despite the fault"
                )
                assert.is_false(continued, "not yet -- the decision is still pending, waiting on the player")

                -- Prove the chain is genuinely intact, not just that a
                -- decision object happens to exist: on_refused must still
                -- drain-advance.
                local on_refused = State.pending_decision.on_refused
                on_refused()
                assert.is_true(continued, "on_refused resolved the decision this fault could have stranded")
            end
        )

        it("still raises action_granted_ap_choose when Bridge.show_movement_range faults", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            _G.Bridge.show_movement_range = function()
                error("simulated Bridge fault")
            end
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            local continued = false
            Phases._run_granted_ap_action(entry, function()
                continued = true
            end)

            assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
            assert.is_false(continued)
        end)

        it("still raises action_granted_ap_choose when Bridge.show_attack_target_buttons faults", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            local saved_targets_fn = Phases._get_valid_attack_targets
            Phases._get_valid_attack_targets = function()
                return { "some_enemy" }
            end
            _G.Bridge.show_attack_target_buttons = function()
                error("simulated Bridge fault")
            end
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            local continued = false
            Phases._run_granted_ap_action(entry, function()
                continued = true
            end)
            Phases._get_valid_attack_targets = saved_targets_fn

            assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
            assert.is_false(continued)
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 / Last Wail review),
        -- Finding 1: this decision (unlike action_granted_ap_choose, fixed
        -- in fix round 1) had no on_refused at all. A UI render failure is
        -- NOT the same as the player clicking "cancel" -- the callback
        -- above never runs, so nothing calls on_done. on_done is `step`
        -- (passed in by _run_granted_ap_action's own loop), the only route
        -- back to the caller's `continue`, which for a G2 raiser (Last
        -- Wail) is the only route back to `finish()` / `done()`. With no
        -- on_refused, a render failure here strands that chain forever
        -- with no error printed (G1).
        it(
            "on_refused (render failure) re-loops via on_done exactly like a cancel, "
                .. "instead of stranding the caller forever with no error printed",
            function()
                -- S50 fix round (V1): the ally must own the skill it answers.
                State.add_test_unit({ unit_id = "ally", owner = "player1", skills = { { name = "Heal", level = 1 } } })
                State.add_test_unit({ unit_id = "wounded", owner = "player1", position = { 0, 1, 2 } })
                local executed = false
                _G.APSkills = {
                    DEFINITIONS = { Heal = { ap_cost = 1, effect = "heal_ally", target_filter = "allies" } },
                    -- S50 CA-11: the answer side asks the one owner of the grant
                    -- exclusion; the REAL rule, not a stub (it accepts Heal).
                    grant_refusal = real_grant_refusal,
                    get_grantable_skills = function()
                        return { { skill_name = "Heal", level = 1, ap_cost = 1 } }
                    end,
                    is_valid_target = function(_uid, _skill, tid)
                        return tid == "wounded"
                    end,
                }
                _G.Actions = {
                    execute_granted_ap_action = function()
                        executed = true
                    end,
                }
                local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
                Phases._run_granted_ap_action(entry, function() end)
                State.resolve_decision({ action = "skill", skill_name = "Heal" })
                assert.are.equal("action_granted_ap_skill_target", State.pending_decision.type)

                local on_refused = State.pending_decision.on_refused
                assert.is_not_nil(on_refused, "must have on_refused (G1) -- a render failure must not strand on_done")
                on_refused()

                assert.is_false(executed, "no execution happened -- this is a decline, not a target pick")
                assert.are.equal(
                    "action_granted_ap_choose",
                    State.pending_decision.type,
                    "re-loops back to the sub-activation's own choice screen, same as cancel"
                )
                assert.are.equal(2, State.pending_decision.context.ap_budget, "no AP spent")
            end
        )

        -- S11: granted-AP picker honors the same multi_target metadata as the
        -- normal skill picker (Onslaught/Sweep used inside Adrenaline /
        -- Unstoppable Rush).
        it("granted-AP Sweep picker injects max/min/distinct from multi_target", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "e1", owner = "player2" })
            State.add_test_unit({ unit_id = "e2", owner = "player2" })
            local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
            Phases._prompt_granted_ap_skill_target(
                "ally",
                "Sweep",
                { effect = "sweep", multi_target = { max = 2, min = 2, distinct = true } },
                entry,
                function() end
            )
            local ctx = State.pending_decision.context
            assert.are.equal(2, ctx.max_targets)
            assert.are.equal(2, ctx.min_targets)
            assert.is_true(ctx.distinct)
        end)

        it("granted-AP Sweep callback forwards full targets array to execute_granted_ap_action", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "e1", owner = "player2" })
            State.add_test_unit({ unit_id = "e2", owner = "player2" })
            local call = nil
            _G.Actions = {
                execute_granted_ap_action = function(uid, sub, params, cb)
                    call = { uid = uid, sub = sub, params = params }
                    cb({ valid = true })
                end,
            }
            local done = false
            Phases._prompt_granted_ap_skill_target(
                "ally",
                "Sweep",
                { effect = "sweep", multi_target = { max = 2, min = 2, distinct = true } },
                { unit_id = "ally", action = "ap_action", ap_budget = 2 },
                function()
                    done = true
                end
            )
            State.pending_decision.callback({ targets = { "e1", "e2" } })
            assert.is_not_nil(call)
            assert.are.equal("skill", call.sub)
            assert.are.same({ "e1", "e2" }, call.params.targets)
            assert.is_true(done)
        end)

        it("granted-AP Sweep with fewer than min valid targets → on_done, no decision", function()
            State.add_test_unit({ unit_id = "ally", owner = "player1" })
            State.add_test_unit({ unit_id = "e1", owner = "player2" })
            State.add_test_unit({ unit_id = "e2", owner = "player2" })
            _G.Combat = {
                validate_melee_attack = function(_uid, tid)
                    return { valid = tid == "e1" }
                end,
            }
            local done = false
            State.pending_decision = nil
            Phases._prompt_granted_ap_skill_target(
                "ally",
                "Sweep",
                { effect = "sweep", multi_target = { max = 2, min = 2, distinct = true } },
                { unit_id = "ally", action = "ap_action", ap_budget = 2 },
                function()
                    done = true
                end
            )
            assert.is_true(done)
            assert.is_nil(State.pending_decision)
        end)

        -- Fix round 3 (2026-08-05 review item 1): _prompt_granted_ap_skill_target
        -- sits one hop further down Last Wail's path than the choose screen
        -- above (fix round 1, Finding 3 already hardened _run_granted_ap_action
        -- itself). A fault in _get_valid_skill_targets before
        -- set_pending_decision used to bypass on_done entirely -- no decision,
        -- no on_refused, no callback -- a silent freeze with the drain
        -- stranded. It is now pcall-wrapped: a fault degrades to "no valid
        -- targets", which reaches on_done() (step()) exactly like a real
        -- empty scan would, looping back to the choose screen instead of
        -- stranding the caller.
        it(
            "a fault in _get_valid_skill_targets before set_pending_decision still reaches on_done "
                .. "(loops back to action_granted_ap_choose) instead of stranding the caller",
            function()
                -- S50 fix round (V1): the ally must own the skill it answers.
                State.add_test_unit({ unit_id = "ally", owner = "player1", skills = { { name = "Heal", level = 1 } } })
                State.add_test_unit({ unit_id = "wounded", owner = "player1", position = { 0, 1, 2 } })
                _G.APSkills = {
                    DEFINITIONS = { Heal = { ap_cost = 1, effect = "heal_ally", target_filter = "allies" } },
                    -- S50 CA-11: the answer side asks the one owner of the grant
                    -- exclusion; the REAL rule, not a stub (it accepts Heal).
                    grant_refusal = real_grant_refusal,
                    get_grantable_skills = function()
                        return { { skill_name = "Heal", level = 1, ap_cost = 1 } }
                    end,
                    is_valid_target = function(_uid, _skill, tid)
                        return tid == "wounded"
                    end,
                }
                local executed = false
                _G.Actions = {
                    execute_granted_ap_action = function()
                        executed = true
                    end,
                }
                local saved_get_valid_skill_targets = Phases._get_valid_skill_targets
                local scans = 0
                Phases._get_valid_skill_targets = function()
                    scans = scans + 1
                    error("simulated fault touching live TTS state")
                end

                local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
                Phases._run_granted_ap_action(entry, function() end)
                State.resolve_decision({ action = "skill", skill_name = "Heal" })

                Phases._get_valid_skill_targets = saved_get_valid_skill_targets

                -- S50: the faulting scan must actually have been REACHED. Without
                -- this, an answer refused before the picker (the S50 answer-side
                -- grant check) satisfies every assertion below vacuously.
                assert.are.equal(1, scans, "the Heal answer must reach the target scan")

                assert.is_false(executed, "no execution happened -- the fault must not silently proceed to attack")
                assert.are.equal(
                    "action_granted_ap_choose",
                    State.pending_decision and State.pending_decision.type,
                    "on_done must still be reached, looping back to the choose screen"
                )
                assert.are.equal(2, State.pending_decision.context.ap_budget, "no AP spent on the faulted attempt")
            end
        )

        it(
            "still raises action_granted_ap_skill_target when Bridge.show_attack_target_buttons "
                .. "faults before set_pending_decision",
            function()
                -- S50 fix round (V1): the ally must own the skill it answers.
                State.add_test_unit({ unit_id = "ally", owner = "player1", skills = { { name = "Heal", level = 1 } } })
                State.add_test_unit({ unit_id = "wounded", owner = "player1", position = { 0, 1, 2 } })
                _G.APSkills = {
                    DEFINITIONS = { Heal = { ap_cost = 1, effect = "heal_ally", target_filter = "allies" } },
                    -- S50 CA-11: the answer side asks the one owner of the grant
                    -- exclusion; the REAL rule, not a stub (it accepts Heal).
                    grant_refusal = real_grant_refusal,
                    get_grantable_skills = function()
                        return { { skill_name = "Heal", level = 1, ap_cost = 1 } }
                    end,
                    is_valid_target = function(_uid, _skill, tid)
                        return tid == "wounded"
                    end,
                }
                _G.Bridge.show_attack_target_buttons = function()
                    error("simulated Bridge fault")
                end

                local entry = { unit_id = "ally", action = "ap_action", ap_budget = 2 }
                Phases._run_granted_ap_action(entry, function() end)
                State.resolve_decision({ action = "skill", skill_name = "Heal" })

                assert.are.equal(
                    "action_granted_ap_skill_target",
                    State.pending_decision and State.pending_decision.type,
                    "the decision must still be raised despite the Bridge fault"
                )

                -- Prove the chain is genuinely intact, not just that a
                -- decision object happens to exist: on_refused must still
                -- resolve back to the choose screen.
                local on_refused = State.pending_decision.on_refused
                assert.is_not_nil(on_refused)
                on_refused()
                assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
            end
        )
    end)

    describe("_skill_needs_target", function()
        it("is true for a target_filter skill", function()
            assert.is_true(Phases._skill_needs_target({ target_filter = "allies" }))
        end)
        it("is true for a melee-combat effect skill (no target_filter)", function()
            assert.is_true(Phases._skill_needs_target({ effect = "smite" }))
        end)
        it("is true for a ranged-combat effect skill (no target_filter)", function()
            assert.is_true(Phases._skill_needs_target({ effect = "bombardment" }))
        end)
        it("is false for a no-target skill", function()
            -- spell_focus carries no target_filter and is in neither the melee
            -- nor ranged combat sets. (sweep used to be the sentinel here, but
            -- S11 made it a melee-combat skill.)
            assert.is_false(Phases._skill_needs_target({ effect = "spell_focus" }))
        end)
        it("is false for an empty def", function()
            assert.is_false(Phases._skill_needs_target({}))
        end)
    end)

    describe("Active-relic action flow (Phase 2H-36)", function()
        local saved_active_relics, saved_actions, saved_apskills, saved_combat, saved_card_db, saved_bridge

        before_each(function()
            saved_active_relics = _G.ActiveRelics
            saved_actions = Actions
            saved_apskills = APSkills
            saved_combat = Combat
            saved_card_db = CARD_DB
            saved_bridge = Bridge
            State._decision_auto_resolver = nil
            _G.CARD_DB = {
                TestSeeker = { card_type = "seeker" },
                TestEnemy = { card_type = "unit" },
                ["Twin Flames"] = { card_type = "channel" },
            }
            -- Suppress unit-button painting; we only care about decision wiring.
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function() end,
                show_movement_range = function() end,
            }
        end)

        after_each(function()
            _G.ActiveRelics = saved_active_relics
            _G.Actions = saved_actions
            _G.APSkills = saved_apskills
            _G.Combat = saved_combat
            _G.CARD_DB = saved_card_db
            _G.Bridge = saved_bridge
            State._decision_auto_resolver = nil
        end)

        it("_prompt_action surfaces available_active_relics in decision context", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }

            _G.APSkills = {
                get_available_skills = function()
                    return {}
                end,
            }
            _G.ActiveRelics = {
                get_available = function(uid)
                    if uid == "atk" then
                        return {
                            {
                                button_id = "fang_melee",
                                label = "Fang (melee)",
                                relic_name = "Fang of the Damned",
                                kind = "attack",
                                attack_type = "melee",
                            },
                        }
                    end
                    return {}
                end,
            }

            Phases._prompt_action()
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            local list = State.pending_decision.context.available_active_relics
            assert.is_not_nil(list)
            assert.are.equal(1, #list)
            assert.are.equal("fang_melee", list[1].button_id)
        end)

        it("_prompt_relic_attack_target sets action_use_fang decision with valid targets", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "vic", owner = "player2", card_name = "TestEnemy" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }

            _G.Combat = {
                validate_melee_attack = function(_a, _t)
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }

            Phases._prompt_relic_attack_target("atk", "Fang of the Damned", "melee")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_use_fang", State.pending_decision.type)
            local ctx = State.pending_decision.context
            assert.are.equal("Fang of the Damned", ctx.relic_name)
            assert.are.equal("melee", ctx.attack_type)
            assert.are.equal(1, #ctx.valid_targets)
            assert.are.equal("vic", ctx.valid_targets[1].unit_id)
        end)

        it("action_use_fang callback dispatches Actions.use_fang on target click", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "vic", owner = "player2", card_name = "TestEnemy" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }

            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }

            local call
            _G.Actions = setmetatable({
                use_fang = function(uid, tid, atk_type, cb)
                    call = { uid = uid, tid = tid, atk_type = atk_type }
                    if cb then
                        cb({ valid = true })
                    end
                end,
            }, { __index = saved_actions })

            Phases._prompt_relic_attack_target("atk", "Fang of the Damned", "melee")
            local d = State.pending_decision
            assert.is_not_nil(d)
            d.callback({ target_id = "vic" })
            assert.is_not_nil(call)
            assert.are.equal("atk", call.uid)
            assert.are.equal("vic", call.tid)
            assert.are.equal("melee", call.atk_type)
        end)

        -- S24 Stage 1 review (MINOR 5). The spec above stubs use_fang with
        -- cb({ valid = true }) while State.current_activation is still set, so
        -- it only ever exercises the _prompt_action() branch. The
        -- _action_after_activation branch had NO coverage from either side --
        -- and Stage 1 made it reachable for the first time by giving Fang's
        -- self-damage cost a real check_defeat/process_defeat (the bearer can
        -- now die paying its own cost, not just to retaliation).
        --
        -- This is the "active-unit-defeated handoff" class: defeating the
        -- active unit mid-flow clears current_activation, and the UI driver
        -- must hand off or the turn freezes with no error. An engine-level
        -- spec cannot see it -- it needs to be driven from the phases layer.
        it("hands off the turn when the Fang bearer dies paying its own cost", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.add_test_unit({ unit_id = "vic", owner = "player2", card_name = "TestEnemy" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }
            State.active_player = "player1"

            _G.Combat = {
                validate_melee_attack = function()
                    return { valid = true }
                end,
                validate_ranged_attack = function()
                    return { valid = false }
                end,
            }

            local handed_off_to, prompted = nil, 0
            local saved_after = Phases._action_after_activation
            local saved_prompt = Phases._prompt_action
            Phases._action_after_activation = function(owner)
                handed_off_to = owner
            end
            Phases._prompt_action = function()
                prompted = prompted + 1
            end

            _G.Actions = setmetatable({
                use_fang = function(_uid, _tid, _atk_type, cb)
                    -- The bearer died paying the 3 self-damage: process_defeat
                    -- has cleared the activation before the callback runs.
                    State.current_activation = nil
                    cb({ valid = true, self_defeated = true })
                end,
            }, { __index = saved_actions })

            Phases._prompt_relic_attack_target("atk", "Fang of the Damned", "melee")
            State.pending_decision.callback({ target_id = "vic" })

            Phases._action_after_activation = saved_after
            Phases._prompt_action = saved_prompt

            assert.are.equal("player1", handed_off_to, "a cleared activation must hand off, or the turn freezes")
            assert.are.equal(0, prompted, "and must NOT re-prompt an activation that no longer exists")
        end)

        it("_prompt_relic_spell_pick sets action_use_spelleater decision with hand spells", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }
            State.players.player1.hand = { "Twin Flames" }

            Phases._prompt_relic_spell_pick("atk", "Spelleater Mask")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_use_spelleater", State.pending_decision.type)
            local ctx = State.pending_decision.context
            assert.are.equal("Spelleater Mask", ctx.relic_name)
            assert.are.equal(1, #ctx.valid_spells)
            assert.are.equal("Twin Flames", ctx.valid_spells[1])
        end)

        it("action_use_spelleater callback dispatches Actions.use_spelleater on spell pick", function()
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "TestSeeker" })
            State.current_activation = { unit_id = "atk", ap = 4, skill_usage = {} }
            State.players.player1.hand = { "Twin Flames" }

            local call
            _G.Actions = setmetatable({
                use_spelleater = function(uid, spell, cb)
                    call = { uid = uid, spell = spell }
                    if cb then
                        cb({ valid = true })
                    end
                end,
            }, { __index = saved_actions })

            Phases._prompt_relic_spell_pick("atk", "Spelleater Mask")
            local d = State.pending_decision
            d.callback({ spell_name = "Twin Flames" })
            assert.is_not_nil(call)
            assert.are.equal("atk", call.uid)
            assert.are.equal("Twin Flames", call.spell)
        end)
    end)

    -- =========================================================
    -- Reforge UI flow (Phase 2H-46)
    -- =========================================================
    describe("Reforge UI flow", function()
        local equip_calls, move_calls
        local saved_effect_registry, saved_engagement, saved_actions, saved_apskills, saved_movement, saved_bridge

        -- The REAL registry, captured at describe-body time, which is load
        -- time and therefore before ANY before_each in the suite. The S27 C3
        -- specs below lay two of its functions over this block's double, and
        -- `saved_effect_registry` cannot serve: it is only whatever
        -- _G.EffectRegistry happened to be when this block's before_each ran,
        -- and under --shuffle an earlier file's after_each can leave that nil
        -- (seed 1786716364: "attempt to index a nil value (upvalue
        -- 'saved_effect_registry')").
        require("effects.registry")
        local real_registry = _G.EffectRegistry

        before_each(function()
            equip_calls = {}
            move_calls = {}
            _G.CARD_DB = _G.CARD_DB or {}
            _G.CARD_DB["RefItem"] = { card_type = "attachment", echo_cost = 1, rank = "basic", name = "RefItem" }
            _G.CARD_DB["RefItemElite"] =
                { card_type = "attachment", echo_cost = 1, rank = "elite", name = "RefItemElite" }
            _G.CARD_DB["RefBasicUnit"] = { card_type = "unit", echo_cost = 1, rank = "basic", name = "RefBasicUnit" }
            _G.CARD_DB["RefSpell"] = { card_type = "channel", rank = "basic", name = "RefSpell" }

            saved_bridge = _G.Bridge
            _G.Bridge = setmetatable({
                show_attack_target_buttons = function() end,
                clear_unit_buttons = function() end,
                move_card_from_discard_to_attachment_slot = function(pk, item, uid)
                    table.insert(move_calls, { pk = pk, item = item, unit_id = uid })
                    return true
                end,
            }, { __index = saved_bridge or {} })

            saved_effect_registry = _G.EffectRegistry
            _G.EffectRegistry = {
                equip_attachment = function(uid, name)
                    table.insert(equip_calls, { unit_id = uid, item = name })
                    -- Reflect engine state push so Bridge offset uses #attachments post-insert.
                    local u = State.units[uid]
                    if u then
                        u.attachments = u.attachments or {}
                        table.insert(u.attachments, name)
                    end
                    return true
                end,
                has_skill = function(_uid, _skill_name)
                    return nil
                end,
            }

            saved_engagement = _G.Engagement
            _G.Engagement = {
                is_engaged = function(_)
                    return false
                end,
            }

            saved_movement = _G.Movement
            _G.Movement = setmetatable({
                is_within = function(_a, _b, _range)
                    return true
                end,
            }, { __index = saved_movement or {} })

            saved_actions = _G.Actions
            _G.Actions = setmetatable({
                has_ap = function(_)
                    return true
                end,
                spend_ap = function(_) end,
                reset = function() end,
            }, { __index = saved_actions or {} })

            saved_apskills = _G.APSkills
            _G.APSkills = {
                DEFINITIONS = {
                    Reforge = {
                        ap_cost = 2,
                        effect = "reforge",
                        target_filter = "reforge",
                        range = 6,
                    },
                },
                use_skill = function(uid, _name, targets, cb)
                    -- Mimic the engine: validate item present, fire equip,
                    -- callback with {valid=true}.
                    local unit = State.units[uid]
                    if unit then
                        local found_at
                        for i, c in ipairs(State.players[unit.owner].discard) do
                            if c == targets[1] then
                                found_at = i
                                break
                            end
                        end
                        if found_at then
                            table.remove(State.players[unit.owner].discard, found_at)
                        end
                    end
                    if EffectRegistry and EffectRegistry.equip_attachment and targets[2] then
                        EffectRegistry.equip_attachment(targets[2], targets[1])
                    end
                    if cb then
                        cb({ valid = true })
                    end
                end,
                can_use_skill = function(_, _)
                    return { valid = true, level = 1 }
                end,
                is_valid_target = function(_, _, _)
                    return true
                end,
            }

            State.current_phase = "action"
            State.active_player = "player1"
            State.current_activation = { unit_id = "caster", ap = 2, skill_usage = {} }
        end)
        after_each(function()
            _G.Bridge = saved_bridge
            _G.EffectRegistry = saved_effect_registry
            _G.Engagement = saved_engagement
            _G.Movement = saved_movement
            _G.Actions = saved_actions
            _G.APSkills = saved_apskills
            if _G.CARD_DB then
                _G.CARD_DB["RefItem"] = nil
                _G.CARD_DB["RefItemElite"] = nil
                _G.CARD_DB["RefBasicUnit"] = nil
                _G.CARD_DB["RefSpell"] = nil
            end
        end)

        local function _seed_caster()
            State.units["caster"] = {
                owner = "player1",
                card_name = "RefBasicUnit",
                position = { 0, 1, 0 },
                guid = "caster_guid",
                skills = { { name = "Reforge", level = 1 } },
                attachments = {},
                stats = { spd = 5, hp = 5 },
            }
        end
        local function _seed_target(uid, owner, card_name, opts)
            opts = opts or {}
            State.units[uid] = {
                owner = owner,
                card_name = card_name,
                position = opts.position or { 0, 1, 2 },
                guid = uid .. "_guid",
                skills = opts.skills or {},
                attachments = opts.attachments or {},
                stats = opts.stats or { spd = 5, hp = 5 },
            }
        end

        it("_valid_discard_attachments returns attachments from the caster's discard only", function()
            State.players.player1.discard = { "RefItem", "RefSpell", "RefBasicUnit", "RefItem" }
            State.players.player2.discard = { "RefItemElite" } -- opponent — ignored
            local got = Phases._valid_discard_attachments("player1")
            assert.are.equal(1, #got) -- de-duped, attachment-only
            assert.are.equal("RefItem", got[1].name)
            assert.are.equal("player1", got[1].from_player)
            assert.is_false(got[1].has_target)
        end)

        it("_action_skill('Reforge') with no targets opens action_select_skill_reforge_item", function()
            _seed_caster()
            State.players.player1.discard = { "RefItem" }
            Phases._action_skill("caster", "Reforge", nil)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_select_skill_reforge_item", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
        end)

        it("auto-skips and re-prompts action when caster's discard has no attachments", function()
            _seed_caster()
            State.players.player1.discard = { "RefSpell", "RefBasicUnit" } -- no attachments
            -- Track that we don't enter the reforge item picker.
            Phases._action_skill("caster", "Reforge", nil)
            local d = State.pending_decision
            -- Could be nil (no follow-up activation) or could be a fresh
            -- action_choose_action prompt; either way, NOT the reforge picker.
            if d then
                assert.are_not.equal("action_select_skill_reforge_item", d.type)
            end
        end)

        it("picking an item opens action_select_skill_reforge_target with the item in context", function()
            _seed_caster()
            _seed_target("ally", "player1", "RefBasicUnit")
            State.players.player1.discard = { "RefItem" }

            Phases._action_skill("caster", "Reforge", nil)
            local d = State.pending_decision
            -- Simulate the discard slot click.
            d.callback({ choice = "RefItem", from_player = "player1" })

            local d2 = State.pending_decision
            assert.is_not_nil(d2)
            assert.are.equal("action_select_skill_reforge_target", d2.type)
            assert.are.equal("RefItem", d2.context.item_name)
        end)

        -- "Ally within X"" includes the caster themselves unless the card text
        -- specifies "OTHER allies" (game rules clarification 2026-05-22). Live-
        -- confirmed by user: Auric Evenhand with Man-at-Arms used Reforge to
        -- equip a second item onto themselves.
        it("_get_reforge_targets includes own + unengaged allies within range AND the caster", function()
            _seed_caster()
            _seed_target("ally1", "player1", "RefBasicUnit") -- valid ally
            _seed_target("enemy", "player2", "RefBasicUnit") -- excluded (enemy)
            local got = Phases._get_reforge_targets("caster", "RefItem", 6)
            local ids = {}
            for _, e in ipairs(got) do
                ids[e.unit_id] = true
            end
            assert.is_true(ids["ally1"])
            assert.is_nil(ids["enemy"])
            assert.is_true(ids["caster"], "caster IS an ally and must be a valid Reforge target")
        end)

        it("_get_reforge_targets excludes out-of-range allies", function()
            _seed_caster()
            _seed_target("ally_far", "player1", "RefBasicUnit")
            _G.Movement.is_within = function(_a, b, _range)
                return b ~= "ally_far"
            end
            local got = Phases._get_reforge_targets("caster", "RefItem", 6)
            for _, e in ipairs(got) do
                assert.are_not.equal("ally_far", e.unit_id)
            end
        end)

        -- Reforge has its own rank rule (skills.lua:967, "item rank ≤ unit
        -- rank") that DOES NOT apply to deploy-phase equip. The action-phase
        -- Reforge picker is the only equip path where rank filtering is
        -- legitimate.
        it("_get_reforge_targets enforces item_rank ≤ unit_rank (Reforge-only rule)", function()
            _seed_caster()
            _seed_target("ally_basic", "player1", "RefBasicUnit")
            local got = Phases._get_reforge_targets("caster", "RefItemElite", 6)
            -- S164 (amended): the caster is basic, and the rank compared is the caster's (the FAQ REFORGE item)
            assert.are.equal(0, #got, "a basic-rank caster must not Reforge an elite item")
        end)

        -- Live regression 2026-05-22: legendary-rank seeker (Auric Evenhand)
        -- was wrongly rejected by both the UI filter (missing entry in the
        -- rank lookup) and the resolver (`or 0` fallback). The two paths now
        -- share Config.RANK_ORDER which includes legendary.
        it("_get_reforge_targets accepts legendary-rank seekers (Auric / etc.)", function()
            _G.CARD_DB["RefSeeker"] = { card_type = "seeker", rank = "legendary", name = "RefSeeker" }
            _seed_caster()
            -- S164 (amended): the rank read is the CASTER's (Reforge: "an item of this unit's rank or lower"; July
            -- 2026 FAQ REFORGE: "The unit using this ability"): a legendary caster passes the lookup
            State.units["caster"].card_name = "RefSeeker"
            _seed_target("ally_seeker", "player1", "RefSeeker")
            local got = Phases._get_reforge_targets("caster", "RefItemElite", 6)
            local found_seeker = false
            for _, e in ipairs(got) do
                if e.unit_id == "ally_seeker" then
                    found_seeker = true
                end
            end
            assert.is_true(found_seeker, "legendary-rank seeker must be a valid elite-item target")
            _G.CARD_DB["RefSeeker"] = nil
        end)

        it("target callback with {target_id, confirmed=true} fires APSkills.use_skill + Bridge move", function()
            _seed_caster()
            _seed_target("ally", "player1", "RefBasicUnit")
            State.players.player1.discard = { "RefItem" }
            local use_calls = {}
            local orig_use = _G.APSkills.use_skill
            _G.APSkills.use_skill = function(uid, name, targets, cb)
                table.insert(use_calls, { uid = uid, name = name, targets = targets })
                orig_use(uid, name, targets, cb)
            end

            Phases._action_skill("caster", "Reforge", nil)
            State.pending_decision.callback({ choice = "RefItem", from_player = "player1" })
            -- Now in reforge_target. Resolve with confirmed payload.
            State.pending_decision.callback({ target_id = "ally", confirmed = true })

            assert.are.equal(1, #use_calls)
            assert.are.equal("Reforge", use_calls[1].name)
            assert.are.equal("RefItem", use_calls[1].targets[1])
            assert.are.equal("ally", use_calls[1].targets[2])
            assert.are.equal(1, #move_calls)
            assert.are.equal("player1", move_calls[1].pk)
            assert.are.equal("RefItem", move_calls[1].item)
            assert.are.equal("ally", move_calls[1].unit_id)
        end)

        -- 🔴 S27 C3. Bridge.move_card_from_discard_to_attachment_slot was
        -- widened in Stage B to hand back the GUID of the card it docked
        -- (bridge.lua's second return, "so the caller can bind it to the
        -- attachment it just equipped") -- and this call site, its ONLY caller,
        -- dropped it on the floor. The capability existed and was exercised
        -- exclusively by a bridge_spec.
        --
        -- The equip above it is two-arg and has to stay that way: the dock
        -- offset is derived from #unit.attachments, so the equip must land
        -- first and the card is only identified afterwards. That ordering is
        -- circular, which is why binding after the fact is the only shape that
        -- works and why EffectRegistry.bind_attachment_guid exists.
        it("binds the docked card to the attachment the Reforge just equipped", function()
            _seed_caster()
            _seed_target("ally", "player1", "RefBasicUnit")
            State.players.player1.discard = { "RefItem" }
            -- The REAL binding primitives, laid over the block's recording
            -- equip double: the binding is the thing under test, so the two
            -- functions that perform and read it are not stubbed.
            _G.EffectRegistry.bind_attachment_guid = real_registry.bind_attachment_guid
            _G.EffectRegistry.attachment_guid = real_registry.attachment_guid
            _G.Bridge.move_card_from_discard_to_attachment_slot = function(pk, item, uid)
                table.insert(move_calls, { pk = pk, item = item, unit_id = uid })
                return true, "reforged_card_guid"
            end

            Phases._action_skill("caster", "Reforge", nil)
            State.pending_decision.callback({ choice = "RefItem", from_player = "player1" })
            State.pending_decision.callback({ target_id = "ally", confirmed = true })

            assert.are.equal(1, #move_calls, "precondition: the dock ran at all")
            assert.are.same({ "RefItem" }, State.units["ally"].attachments, "precondition: and the equip landed")
            assert.are.equal(
                "reforged_card_guid",
                EffectRegistry.attachment_guid(State.units["ally"], 1),
                "an unbound attachment cannot be moved by anything downstream -- the deploy swap SKIPS it, so a "
                    .. "swap of a Reforged item against a bound one moves exactly one card"
            )
        end)

        it("binds at the index the equip just APPENDED, not at slot 1", function()
            _seed_caster()
            -- A Man-at-Arms ally already carrying one item: the Reforged card
            -- lands in slot 2, and slot 1 already names a different object.
            _seed_target("ally", "player1", "RefBasicUnit", {
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = { "RefItemElite" },
            })
            State.units["ally"].attachment_guids = { "first_card_guid" }
            State.players.player1.discard = { "RefItem" }
            _G.EffectRegistry.bind_attachment_guid = real_registry.bind_attachment_guid
            _G.EffectRegistry.attachment_guid = real_registry.attachment_guid
            _G.Bridge.move_card_from_discard_to_attachment_slot = function()
                return true, "reforged_card_guid"
            end

            Phases._action_skill("caster", "Reforge", nil)
            State.pending_decision.callback({ choice = "RefItem", from_player = "player1" })
            State.pending_decision.callback({ target_id = "ally", confirmed = true })

            assert.are.same({ "RefItemElite", "RefItem" }, State.units["ally"].attachments, "precondition")
            assert.are.equal(
                "first_card_guid",
                EffectRegistry.attachment_guid(State.units["ally"], 1),
                "the item that was already there must keep its own card -- a fixed slot 1 would steal it, and "
                    .. "the Bridge docks the new card at a DIFFERENT physical offset either way"
            )
            assert.are.equal("reforged_card_guid", EffectRegistry.attachment_guid(State.units["ally"], 2))
        end)

        -- 🔴 The equip this binds after is UNCHECKED at the resolver
        -- (effects/skills.lua:1168 calls EffectRegistry.equip_attachment and
        -- then reports `valid = true` regardless), and equip refuses on Clumsy
        -- and on a full slot. So "the resolver succeeded" does NOT prove an
        -- entry was appended, and binding at #attachments in that case would
        -- staple the docked card's GUID onto an attachment that was already
        -- there -- whose own card is elsewhere on the table. The next defeat or
        -- swap would then fly the wrong card across the board.
        it("binds nothing when the resolver reported success but the equip did not land", function()
            _seed_caster()
            -- Man-at-Arms so the target list is non-empty at paint time: the
            -- refusal has to arrive AFTER the pickers, which is the only way a
            -- live game reaches it (the resolver re-validates rank, range and
            -- the discard -- never the slot, and never Clumsy).
            _seed_target("ally", "player1", "RefBasicUnit", {
                attachments = { "RefItemElite" },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            State.units["ally"].attachment_guids = { "first_card_guid" }
            State.players.player1.discard = { "RefItem" }
            _G.EffectRegistry.bind_attachment_guid = real_registry.bind_attachment_guid
            _G.EffectRegistry.attachment_guid = real_registry.attachment_guid
            _G.EffectRegistry.equip_attachment = function()
                return false, "unit cannot equip attachments"
            end
            _G.Bridge.move_card_from_discard_to_attachment_slot = function()
                return true, "reforged_card_guid"
            end

            Phases._action_skill("caster", "Reforge", nil)
            State.pending_decision.callback({ choice = "RefItem", from_player = "player1" })
            State.pending_decision.callback({ target_id = "ally", confirmed = true })

            assert.are.same({ "RefItemElite" }, State.units["ally"].attachments, "precondition: the equip refused")
            assert.are.equal(
                "first_card_guid",
                EffectRegistry.attachment_guid(State.units["ally"], 1),
                "the attachment that WAS there keeps its own card -- the tail of the list is not the entry this "
                    .. "Reforge created, because it created none"
            )
        end)

        it("binds nothing when the Bridge could not find the card in the discard", function()
            _seed_caster()
            _seed_target("ally", "player1", "RefBasicUnit")
            State.players.player1.discard = { "RefItem" }
            _G.EffectRegistry.bind_attachment_guid = real_registry.bind_attachment_guid
            _G.EffectRegistry.attachment_guid = real_registry.attachment_guid
            -- Every one of the Bridge's four failure paths returns false and
            -- nothing else (bridge.lua:5715/5719/5723/5787).
            _G.Bridge.move_card_from_discard_to_attachment_slot = function()
                return false
            end

            Phases._action_skill("caster", "Reforge", nil)
            State.pending_decision.callback({ choice = "RefItem", from_player = "player1" })
            State.pending_decision.callback({ target_id = "ally", confirmed = true })

            assert.are.same({ "RefItem" }, State.units["ally"].attachments, "the ENGINE equip already happened")
            assert.is_nil(
                EffectRegistry.attachment_guid(State.units["ally"], 1),
                "there is no object to name -- binding a guess here would fly some other card across the table "
                    .. "on the next swap or defeat"
            )
        end)

        it("target click WITHOUT confirmed payload re-opens the item picker (cancel path)", function()
            _seed_caster()
            _seed_target("ally", "player1", "RefBasicUnit")
            State.players.player1.discard = { "RefItem" }

            Phases._action_skill("caster", "Reforge", nil)
            State.pending_decision.callback({ choice = "RefItem", from_player = "player1" })
            -- Confirm dialog cancelled — callback fires with "cancel".
            State.pending_decision.callback("cancel")

            local d = State.pending_decision
            assert.is_not_nil(d)
            assert.are.equal("action_select_skill_reforge_item", d.type)
            assert.are.equal(0, #move_calls)
        end)

        it("item picker cancel returns to action without spending AP", function()
            _seed_caster()
            State.players.player1.discard = { "RefItem" }
            Phases._action_skill("caster", "Reforge", nil)
            State.pending_decision.callback({ choice = "cancel" })
            -- No equip / no Bridge move fired.
            assert.are.equal(0, #equip_calls)
            assert.are.equal(0, #move_calls)
        end)
    end)

    -- =========================================================
    -- Necromancy / Call Spellbound seat path (S24 Stage 7)
    -- =========================================================
    --
    -- These specs drive Phases._action_skill -- the REAL entry point a skill
    -- panel click lands on -- and never call the resolvers directly. That is
    -- the whole point: both resolvers already worked in isolation, and a spec
    -- calling APSkills.use_skill(uid, "Necromancy", {"Disgraced Kinship"}, cb)
    -- passed all along while the skill was completely unusable in a real game.
    -- APSkills.DEFINITIONS carried no target_filter for either skill, so
    -- Phases._skill_needs_target returned false, _action_skill skipped every
    -- picker branch and called use_skill with an EMPTY targets array, and both
    -- resolvers rejected on their first line ("necromancy requires a card
    -- name" / "call spellbound requires card name and action"). The AP was
    -- refunded and the player saw a failure message. The FIRST spec in each
    -- block pins exactly that.
    --
    -- APSkills is deliberately NOT stubbed here: it is the module under test
    -- (its DEFINITIONS drive the routing). Only its collaborators are.
    describe("Necromancy / Call Spellbound seat path", function()
        require("cards")
        require("effects.registry")
        require("bridge")
        -- S25 Stage D: Call Spellbound's deploy branch binds the unit's physical
        -- card through Skills' _bind_summoned_card, which delegates to
        -- Spells._bind_summoned_card and short-circuits when _G.Spells is nil.
        -- Without this require the block is green in file order and red on the
        -- --shuffle seeds that reach it before any spec that loads spells (G8).
        require("effects.spells")

        local saved = {}
        local prompt_action_calls, use_skill_calls, claim_calls, bridge_calls

        before_each(function()
            prompt_action_calls = 0
            use_skill_calls = {}
            claim_calls = {}
            bridge_calls = {}

            saved.prompt_action = Phases._prompt_action
            Phases._prompt_action = function()
                prompt_action_calls = prompt_action_calls + 1
            end

            saved.bridge = _G.Bridge
            _G.Bridge = setmetatable({
                show_attack_target_buttons = function() end,
                clear_unit_buttons = function() end,
                claim_standee_for_card = function(card_name, owner, position, cb)
                    table.insert(claim_calls, { card_name = card_name, owner = owner, position = position })
                    if cb then
                        cb(true, "STANDEE_" .. card_name, card_name)
                    end
                end,
                take_deck_card_to_hand = function(pk, card_name, cb)
                    table.insert(bridge_calls, { "take", pk, card_name })
                    if cb then
                        cb(true)
                    end
                end,
                -- S25 Stage D: Call Spellbound's deploy branch retired the
                -- Phases._mirror_deck_card_to_battlefield hand-zone detour and
                -- now binds the card straight into the deployed-card area, so
                -- the physical take goes through this primitive instead.
                take_card_to_deployed_area = function(pk, card_name, source, cb)
                    table.insert(bridge_calls, { "take", pk, card_name, source })
                    if cb then
                        cb(true, "CARD_" .. card_name, source)
                    end
                end,
                shuffle_deck = function(pk)
                    table.insert(bridge_calls, { "shuffle", pk })
                end,
            }, { __index = saved.bridge or {} })

            saved.movement = _G.Movement
            _G.Movement = setmetatable({
                xyz = function(p)
                    if type(p) ~= "table" then
                        return 0, 1, 0
                    end
                    return p.x or p[1] or 0, p.y or p[2] or 1, p.z or p[3] or 0
                end,
                is_within = function()
                    return true
                end,
                -- S59 (CA-18): the summon ring reads the caster's base through
                -- the one accessor; this file never loads movement.lua.
                base_radius_of = function()
                    return 0.75
                end,
            }, { __index = saved.movement or {} })

            saved.actions = _G.Actions
            _G.Actions = setmetatable({
                has_ap = function()
                    return true
                end,
                spend_ap = function()
                    return true
                end,
            }, { __index = saved.actions or {} })

            saved.engagement = _G.Engagement
            _G.Engagement = setmetatable({
                check_retaliation = function()
                    return { retaliators = {} }
                end,
            }, { __index = saved.engagement or {} })

            -- Method stubs on the REAL EffectRegistry so card_has_subtype
            -- (the load-bearing subtype predicate) stays genuine.
            saved.has_skill = EffectRegistry.has_skill
            EffectRegistry.has_skill = function(_uid, _skill)
                return 1
            end
            saved.register_unit_skills = EffectRegistry.register_unit_skills
            EffectRegistry.register_unit_skills = function() end

            saved.use_skill = APSkills.use_skill
            APSkills.use_skill = function(uid, skill_name, targets, cb)
                table.insert(use_skill_calls, { uid = uid, skill_name = skill_name, targets = targets })
                saved.use_skill(uid, skill_name, targets, cb)
            end

            State.current_phase = "action"
            State.active_player = "player1"
            State.units["caster"] = {
                owner = "player1",
                card_name = "Countess Morrida Umberland",
                position = { 0, 1, 0 },
                guid = "caster_guid",
                skills = {},
                attachments = {},
                conditions = {},
                stats = { spd = 5, hp = 10 },
                health = 10,
                max_health = 10,
            }
            State.current_activation = { unit_id = "caster", ap = 2, skill_usage = {} }
        end)

        after_each(function()
            Phases._prompt_action = saved.prompt_action
            APSkills.use_skill = saved.use_skill
            EffectRegistry.has_skill = saved.has_skill
            EffectRegistry.register_unit_skills = saved.register_unit_skills
            _G.Bridge = saved.bridge
            _G.Movement = saved.movement
            _G.Actions = saved.actions
            _G.Engagement = saved.engagement
            Phases._action_mode = nil
            Phases._pending_necromancy_skill = nil
            Phases._pending_call_spellbound_skill = nil
        end)

        -- -----------------------------------------------------
        -- Necromancy
        -- -----------------------------------------------------
        describe("Necromancy", function()
            it("DEFINITIONS carries a target_filter, so _skill_needs_target is true", function()
                local def = APSkills.DEFINITIONS["Necromancy"]
                assert.are.equal("necromancy", def.target_filter)
                assert.is_true(Phases._skill_needs_target(def))
            end)

            it("_action_skill with no targets opens the discard picker instead of failing", function()
                State.players.player1.discard = { "Disgraced Kinship" }
                Phases._action_skill("caster", "Necromancy", nil)
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("action_select_skill_necromancy", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key)
                -- The old behaviour: use_skill fired immediately with {}.
                assert.are.equal(0, #use_skill_calls)
                assert.are.equal(0, prompt_action_calls)
            end)

            it("lists only basic Fallen-subtype units, de-duped by name", function()
                State.players.player1.discard = {
                    "Disgraced Kinship", -- basic, Fallen  -> in
                    "Disgraced Kinship", -- duplicate      -> collapsed
                    "Stitched Corpse", -- basic, Fallen  -> in
                    "Disciple of Anush-Vah", -- basic Legion, subtypes {Human} -> OUT
                    "Fleshripper", -- elite Fallen   -> OUT
                    "Tarok Beast", -- Primal Blood   -> OUT
                }
                local got = Phases._valid_necromancy_cards("player1")
                assert.are.equal(2, #got)
                assert.are.equal("Disgraced Kinship", got[1].name)
                assert.are.equal("Stitched Corpse", got[2].name)
                assert.are.equal("player1", got[1].from_player)
            end)

            it("auto-skips to the action prompt when nothing in the discard qualifies", function()
                State.players.player1.discard = { "Disciple of Anush-Vah", "Fleshripper" }
                Phases._action_skill("caster", "Necromancy", nil)
                assert.is_nil(State.pending_decision)
                assert.are.equal(1, prompt_action_calls)
                assert.are.equal(0, #use_skill_calls)
            end)

            it("a discard-slot pick raises the unit and binds the claimed standee", function()
                State.players.player1.discard = { "Disgraced Kinship" }
                Phases._action_skill("caster", "Necromancy", nil)
                -- The shape onDiscardPickBtnNClick resolves with.
                State.pending_decision.callback({ choice = "Disgraced Kinship", from_player = "player1" })

                assert.are.equal(1, #use_skill_calls)
                assert.are.equal("Necromancy", use_skill_calls[1].skill_name)
                assert.are.same({ "Disgraced Kinship" }, use_skill_calls[1].targets)

                local raised
                for uid, u in pairs(State.units) do
                    if uid ~= "caster" then
                        raised = u
                    end
                end
                assert.is_not_nil(raised, "a unit was raised")
                assert.are.equal("Disgraced Kinship", raised.card_name)
                assert.are.equal("STANDEE_Disgraced Kinship", raised.guid)
                assert.are.equal(1, #claim_calls)
                assert.are.equal(0, #State.players.player1.discard)
                assert.is_nil(Phases._action_mode)
                assert.is_nil(Phases._pending_necromancy_skill)
            end)

            it("cancel returns to the action prompt exactly once, spending nothing", function()
                State.players.player1.discard = { "Disgraced Kinship" }
                Phases._action_skill("caster", "Necromancy", nil)
                State.pending_decision.callback({ choice = "cancel" })

                assert.are.equal(1, prompt_action_calls)
                assert.are.equal(0, #use_skill_calls)
                assert.are.equal(1, #State.players.player1.discard)
                assert.is_nil(Phases._action_mode)
                assert.is_nil(Phases._pending_necromancy_skill)
            end)

            it("a pick that is not on the painted list reaches the terminal once and raises nothing", function()
                State.players.player1.discard = { "Disgraced Kinship" }
                Phases._action_skill("caster", "Necromancy", nil)
                State.pending_decision.callback({ choice = "Stitched Corpse", from_player = "player1" })

                assert.are.equal(1, prompt_action_calls)
                assert.are.equal(0, #use_skill_calls)
                assert.are.equal(1, #State.players.player1.discard)
            end)

            it("a nil resolve reaches the terminal once", function()
                State.players.player1.discard = { "Disgraced Kinship" }
                Phases._action_skill("caster", "Necromancy", nil)
                State.pending_decision.callback(nil)
                assert.are.equal(1, prompt_action_calls)
                assert.are.equal(0, #use_skill_calls)
            end)
        end)

        -- -----------------------------------------------------
        -- Call Spellbound
        -- -----------------------------------------------------
        describe("Call Spellbound", function()
            -- S292 (ring F28, owner 2026-12-24): playing the card costs its echo; the seat can pay.
            before_each(function()
                State.players.player1.echo = 20
            end)

            it("DEFINITIONS carries a target_filter, so _skill_needs_target is true", function()
                local def = APSkills.DEFINITIONS["Call Spellbound"]
                assert.are.equal("call_spellbound", def.target_filter)
                assert.is_true(Phases._skill_needs_target(def))
            end)

            it("_action_skill with no targets opens the deck card picker instead of failing", function()
                State.players.player1.deck = { "Footman", "Spellbound Gargoyle" }
                Phases._action_skill("caster", "Call Spellbound", nil)
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("action_select_skill_call_spellbound", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key)
                assert.are.same({ "Spellbound Gargoyle" }, State.pending_decision.context.matches)
                assert.are.equal(0, #use_skill_calls)
            end)

            -- No rank filter (the text imposes none) and no faction filter
            -- (Uncaged Experiment's faction is null) -- subtype only.
            it("lists every distinct Spellbound card regardless of rank or faction", function()
                State.players.player1.deck = {
                    "Spellbound Gargoyle", -- basic
                    "Spellbound Gargoyle", -- duplicate -> collapsed
                    "Spellbound Devourer", -- no rank
                    "Uncaged Experiment", -- faction null
                    "Footman", -- not Spellbound
                }
                local got = Phases._valid_call_spellbound_cards("player1")
                assert.are.same({ "Spellbound Gargoyle", "Spellbound Devourer", "Uncaged Experiment" }, got)
            end)

            it("auto-skips to the action prompt when the deck holds no Spellbound card", function()
                State.players.player1.deck = { "Footman", "Tarok Beast" }
                Phases._action_skill("caster", "Call Spellbound", nil)
                assert.is_nil(State.pending_decision)
                assert.are.equal(1, prompt_action_calls)
                assert.are.equal(0, #use_skill_calls)
            end)

            it("a card-pick opens the deploy-or-hand prompt without spending AP yet", function()
                State.players.player1.deck = { "Spellbound Gargoyle" }
                Phases._action_skill("caster", "Call Spellbound", nil)
                -- The shape onSwiftReactionBtnNClick resolves with.
                State.pending_decision.callback({ card_name = "Spellbound Gargoyle" })

                local d = State.pending_decision
                assert.is_not_nil(d)
                assert.are.equal("action_select_skill_call_spellbound_mode", d.type)
                assert.are.equal("Spellbound Gargoyle", d.context.card_name)
                assert.is_true(d.context.deployable)
                assert.are.equal(0, #use_skill_calls)
                assert.are.equal(1, #State.players.player1.deck, "card is still in the deck until a mode is chosen")
            end)

            it("choosing Deploy summons the unit with a claimed standee", function()
                State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }
                Phases._action_skill("caster", "Call Spellbound", nil)
                State.pending_decision.callback({ card_name = "Spellbound Gargoyle" })
                State.pending_decision.callback({ mode = "deploy" })

                assert.are.equal(1, #use_skill_calls)
                assert.are.same({ "Spellbound Gargoyle", "deploy" }, use_skill_calls[1].targets)
                local summoned
                for uid, u in pairs(State.units) do
                    if uid ~= "caster" then
                        summoned = u
                    end
                end
                assert.is_not_nil(summoned)
                assert.are.equal("STANDEE_Spellbound Gargoyle", summoned.guid)
                assert.are.equal(1, #claim_calls)
                -- The deploy branch runs the physical deck mirror too. It used
                -- to run NOTHING physical, so the card stayed in the real deck
                -- while the logical deck lost it and got reshuffled -- from the
                -- next Bridge.draw_card on, the player was dealt a card the
                -- engine had not popped. Take BEFORE shuffle: Bridge.shuffle_deck
                -- rebuilds the logical deck FROM the physical one, so shuffling
                -- first would put the called card straight back.
                assert.are.equal(2, #bridge_calls)
                assert.are.equal("take", bridge_calls[1][1])
                assert.are.equal("Spellbound Gargoyle", bridge_calls[1][3])
                assert.are.equal("shuffle", bridge_calls[2][1])
                assert.is_nil(Phases._action_mode)
                assert.is_nil(Phases._pending_call_spellbound_skill)
            end)

            it("choosing Add to hand reveals it, mirrors take-then-shuffle, and summons nothing", function()
                State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }
                State.players.player1.hand = {}
                Phases._action_skill("caster", "Call Spellbound", nil)
                State.pending_decision.callback({ card_name = "Spellbound Gargoyle" })
                State.pending_decision.callback({ mode = "hand" })

                assert.are.same({ "Spellbound Gargoyle", "hand" }, use_skill_calls[1].targets)
                assert.are.same({ "Spellbound Gargoyle" }, State.players.player1.hand)
                assert.are.equal(0, #claim_calls)
                assert.are.equal(2, #bridge_calls)
                assert.are.equal("take", bridge_calls[1][1])
                assert.are.equal("shuffle", bridge_calls[2][1])
                local extra = 0
                for uid in pairs(State.units) do
                    if uid ~= "caster" then
                        extra = extra + 1
                    end
                end
                assert.are.equal(0, extra)
            end)

            -- "You MAY deploy it. OTHERWISE, reveal it and add it to your
            -- hand." Hand is the fallback, not a third option -- an
            -- unrecognised resolve at the mode step must not strand the card
            -- (nor freeze on a prompt with no exit).
            it("an unrecognised resolve at the mode step falls back to the hand branch", function()
                State.players.player1.deck = { "Spellbound Gargoyle" }
                State.players.player1.hand = {}
                Phases._action_skill("caster", "Call Spellbound", nil)
                State.pending_decision.callback({ card_name = "Spellbound Gargoyle" })
                State.pending_decision.callback(nil)

                assert.are.same({ "Spellbound Gargoyle", "hand" }, use_skill_calls[1].targets)
                assert.are.same({ "Spellbound Gargoyle" }, State.players.player1.hand)
            end)

            it("Decline at the card pick returns to the action prompt once, deck untouched", function()
                State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }
                Phases._action_skill("caster", "Call Spellbound", nil)
                State.pending_decision.callback("decline")

                assert.are.equal(1, prompt_action_calls)
                assert.are.equal(0, #use_skill_calls)
                assert.are.equal(2, #State.players.player1.deck)
                assert.is_nil(Phases._action_mode)
                assert.is_nil(Phases._pending_call_spellbound_skill)
            end)

            it("a card-pick that is not on the painted list reaches the terminal once", function()
                State.players.player1.deck = { "Spellbound Gargoyle" }
                Phases._action_skill("caster", "Call Spellbound", nil)
                State.pending_decision.callback({ card_name = "Arcane Sentinel" })

                assert.are.equal(1, prompt_action_calls)
                assert.are.equal(0, #use_skill_calls)
                assert.are.equal(1, #State.players.player1.deck)
            end)
        end)

        -- Both filters drive a bespoke picker chain that the granted-AP
        -- sub-activation cannot render, so neither may be offered there.
        it("neither skill is offered inside a granted-AP sub-activation", function()
            State.units["ally"] = {
                owner = "player1",
                card_name = "Countess Morrida Umberland",
                position = { 0, 1, 0 },
                skills = {},
                attachments = {},
                conditions = {},
            }
            local grantable = APSkills.get_grantable_skills("ally", 2)
            for _, entry in ipairs(grantable) do
                assert.are_not.equal("Necromancy", entry.skill_name)
                assert.are_not.equal("Call Spellbound", entry.skill_name)
            end
        end)
    end)

    -- =========================================================
    -- Single Minded action gate (Sweep S9)
    -- =========================================================
    -- SKILL_DB["Single Minded"]: the unit may only move OR attack this
    -- activation (committing on the first successful action of either kind),
    -- and may perform one free action of that kind. The gate in
    -- _action_execute classifies each chosen action and blocks the opposite
    -- kind plus skill/spell/shift outright. Commit happens on the success
    -- paths (free-consume / charge callback), not in the gate itself.
    describe("Single Minded action gate", function()
        local saved = {}
        local calls
        local msgs
        local saved_print
        local saved_actions

        before_each(function()
            -- Minimal Actions stub: the gate calls frenzied_charge_required and
            -- the undo branch delegates to the real State.pop_undo so the
            -- "undo reverts the lock" assertion exercises genuine behavior.
            saved_actions = _G.Actions
            _G.Actions = {
                frenzied_charge_required = function()
                    return false
                end,
                undo_last_action = function()
                    if State.pop_undo() then
                        return { valid = true }
                    end
                    return { valid = false, reason = "no action to undo" }
                end,
            }
            State.current_phase = "action"
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                guid = "GUID_u1",
            })
            State.current_activation = {
                unit_id = "u1",
                ap = 2,
                single_minded = true,
                sm_choice = nil,
                sm_free_used = false,
            }
            calls = {}
            saved.move = Phases._action_move
            saved.attack = Phases._action_attack
            saved.charge = Phases._action_charge_drag
            saved.shift = Phases._action_shift
            saved.skill = Phases._action_skill
            saved.spell = Phases._action_spell
            saved.prompt = Phases._prompt_action
            saved.snap = Phases._snap_standee_to
            Phases._action_move = function()
                calls.move = (calls.move or 0) + 1
            end
            Phases._action_attack = function()
                calls.attack = (calls.attack or 0) + 1
            end
            Phases._action_charge_drag = function()
                calls.charge = (calls.charge or 0) + 1
            end
            Phases._action_shift = function()
                calls.shift = (calls.shift or 0) + 1
            end
            Phases._action_skill = function()
                calls.skill = (calls.skill or 0) + 1
            end
            Phases._action_spell = function()
                calls.spell = (calls.spell or 0) + 1
            end
            Phases._prompt_action = function()
                calls.prompt = (calls.prompt or 0) + 1
            end
            Phases._snap_standee_to = function()
                calls.snap = (calls.snap or 0) + 1
            end
            msgs = {}
            saved_print = _G.printToAll
            _G.printToAll = function(m)
                table.insert(msgs, m)
            end
        end)

        after_each(function()
            Phases._action_move = saved.move
            Phases._action_attack = saved.attack
            Phases._action_charge_drag = saved.charge
            Phases._action_shift = saved.shift
            Phases._action_skill = saved.skill
            Phases._action_spell = saved.spell
            Phases._prompt_action = saved.prompt
            Phases._snap_standee_to = saved.snap
            _G.printToAll = saved_print
            _G.Actions = saved_actions
        end)

        local function had_block_msg()
            for _, m in ipairs(msgs) do
                if type(m) == "string" and m:find("Single Minded") then
                    return true
                end
            end
            return false
        end

        it("uncommitted: move dispatches", function()
            Phases._action_execute({ action = "move", destination = { 1, 1, 0 } })
            assert.are.equal(1, calls.move)
        end)

        it("uncommitted: attack dispatches", function()
            Phases._action_execute({ action = "attack", target_id = "e1" })
            assert.are.equal(1, calls.attack)
        end)

        -- S125 (FAQ July 2026 SINGLE MINDED): "Q: Can a unit with this ability
        -- perform actions that are not attack or move (such as a charge or a
        -- shift)? A: No." -- was "charge dispatches" (a charge counted as an
        -- attack, S97).
        it("uncommitted: charge is blocked outright and snaps the standee back", function()
            Phases._action_execute({ action = "charge", destination = { 2, 1, 0 } })
            assert.is_nil(calls.charge)
            assert.is_true(had_block_msg())
            assert.are.equal(1, calls.snap)
        end)

        it("move-locked: attack is blocked with a message", function()
            State.current_activation.sm_choice = "move"
            Phases._action_execute({ action = "attack", target_id = "e1" })
            assert.is_nil(calls.attack)
            assert.is_true(had_block_msg())
            assert.are.equal(1, calls.prompt)
        end)

        it("move-locked: charge is blocked and snaps standee back", function()
            State.current_activation.sm_choice = "move"
            Phases._action_execute({ action = "charge", destination = { 2, 1, 0 } })
            assert.is_nil(calls.charge)
            assert.is_true(had_block_msg())
            assert.are.equal(1, calls.snap)
        end)

        it("attack-locked: plain move is blocked and snaps standee back", function()
            State.current_activation.sm_choice = "attack"
            Phases._action_execute({ action = "move", destination = { 1, 1, 0 } })
            assert.is_nil(calls.move)
            assert.is_true(had_block_msg())
            assert.are.equal(1, calls.snap)
        end)

        it("attack-locked: attack still dispatches", function()
            State.current_activation.sm_choice = "attack"
            Phases._action_execute({ action = "attack", target_id = "e1" })
            assert.are.equal(1, calls.attack)
        end)

        it("attack-locked: charge is blocked too (S125, FAQ SINGLE MINDED)", function()
            State.current_activation.sm_choice = "attack"
            Phases._action_execute({ action = "charge", destination = { 2, 1, 0 } })
            assert.is_nil(calls.charge)
            assert.is_true(had_block_msg())
        end)

        it("skill is blocked outright under Single Minded", function()
            Phases._action_execute({ action = "skill", skill_name = "Smite" })
            assert.is_nil(calls.skill)
            assert.is_true(had_block_msg())
        end)

        it("spell/channel is allowed under Single Minded (independent card play, not an action)", function()
            Phases._action_execute({ action = "spell", card_name = "Bolt" })
            assert.are.equal(1, calls.spell)
        end)

        it("spell is allowed even when committed to a move/attack kind", function()
            State.current_activation.sm_choice = "move"
            Phases._action_execute({ action = "spell", card_name = "Bolt" })
            assert.are.equal(1, calls.spell)
        end)

        it("shift is blocked outright and snaps standee back", function()
            Phases._action_execute({ action = "shift", destination = { 1, 1, 0 } })
            assert.is_nil(calls.shift)
            assert.is_true(had_block_msg())
            assert.are.equal(1, calls.snap)
        end)

        it("undo reverts the lock (sm_choice cleared)", function()
            -- Snapshot uncommitted, then commit to move, then undo.
            State.push_undo()
            State.current_activation.sm_choice = "move"
            State.current_activation.sm_free_used = true
            Phases._action_execute({ action = "undo" })
            assert.is_nil(State.current_activation.sm_choice)
            assert.is_falsy(State.current_activation.sm_free_used)
        end)
    end)

    -- _prompt_action suppresses attack target buttons while Single Minded is
    -- locked into move-kind (the red Target buttons would be dead clicks).
    describe("Single Minded attack-button suppression", function()
        local saved_bridge, saved_targets, shown, saved_actions

        before_each(function()
            saved_bridge = _G.Bridge
            saved_targets = Phases._get_valid_attack_targets
            saved_actions = _G.Actions
            _G.Actions = {
                has_free_move = function()
                    return true
                end,
                sm_free_attack_available = function()
                    return true
                end,
            }
            shown = {}
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function(targets)
                    table.insert(shown, targets)
                end,
            }
            Phases._get_valid_attack_targets = function()
                return { { unit_id = "e1" } }
            end
            State.current_phase = "action"
            State.add_test_unit({ unit_id = "u1", owner = "player1", card_name = "X" })
        end)

        after_each(function()
            _G.Bridge = saved_bridge
            Phases._get_valid_attack_targets = saved_targets
            _G.Actions = saved_actions
        end)

        it("suppresses attack buttons when move-locked", function()
            State.current_activation = { unit_id = "u1", ap = 2, single_minded = true, sm_choice = "move" }
            Phases._prompt_action()
            assert.are.equal(0, #shown)
        end)

        it("shows attack buttons when uncommitted", function()
            State.current_activation = { unit_id = "u1", ap = 2, single_minded = true, sm_choice = nil }
            Phases._prompt_action()
            assert.are.equal(1, #shown)
        end)
    end)

    -- Post-move handoff. Phases._prompt_action silently returns when
    -- State.current_activation is nil and has no pending_decision guard, yet
    -- three call sites tail-call it unconditionally after firing
    -- on_move_resolved (move :711, charge early-out :992, shift :1117). An
    -- on_move_resolved handler that defeats the mover (Hazardous terrain) or
    -- raises its own prompt therefore freezes the turn or gets clobbered.
    -- Phases._resume_after_move is the shared handoff — the twin of the two
    -- guards already present in _action_activate (:281-303).
    describe("_resume_after_move (post-move handoff)", function()
        local saved = {}
        local saved_g = {}
        local calls

        before_each(function()
            State.current_phase = "action"
            State.active_player = "player1"
            State.pending_decision = nil
            State.current_activation = nil
            State._decision_auto_resolver = nil
            Phases._action_mode = nil

            calls = { prompt = 0, after = 0, after_owner = nil, hide = 0 }

            saved.prompt = Phases._prompt_action
            saved.after = Phases._action_after_activation
            Phases._prompt_action = function()
                calls.prompt = calls.prompt + 1
            end
            Phases._action_after_activation = function(owner)
                calls.after = calls.after + 1
                calls.after_owner = owner
            end

            saved_g.Bridge = _G.Bridge
            saved_g.Movement = _G.Movement
            saved_g.Actions = _G.Actions
            saved_g.Engagement = _G.Engagement
            saved_g.Combat = _G.Combat
            saved_g.UI_Engine = _G.UI_Engine

            -- Bridge deliberately carries only hide_movement_range: no
            -- move_unit / clamp_to_no_overlap, so the handlers take their
            -- headless "write State.units[uid].position directly" path.
            _G.Bridge = {
                hide_movement_range = function()
                    calls.hide = calls.hide + 1
                end,
            }
            _G.Movement = {
                clamp_to_speed = function(_, dest)
                    return dest, false
                end,
                validate_move = function()
                    return { valid = true }
                end,
                validate_shift = function()
                    return { valid = true }
                end,
                validate_charge = function()
                    return { valid = true }
                end,
                has_clear_charge_path = function()
                    return true, nil
                end,
                -- S59 (CA-20): the executor's landing check is now one
                -- predicate; this harness is about the post-move tail, so it
                -- answers "legal" like the two stubs above it.
                validate_charge_destination = function()
                    return { valid = true }
                end,
                base_radius_of = function()
                    return 0.75
                end,
            }
            _G.Actions = {
                has_free_move = function()
                    return true
                end,
                use_free_move = function() end,
                spend_ap = function()
                    return true
                end,
                end_activation = function()
                    State.current_activation = nil
                    return { valid = true }
                end,
            }
            _G.Engagement = {
                update = function() end,
                is_engaged = function()
                    return false
                end,
                check_retaliation = function()
                    return { retaliators = {} }
                end,
            }
            _G.Combat = {
                effective_stat = function()
                    return 6
                end,
            }
            _G.UI_Engine = { update = function() end }
        end)

        after_each(function()
            Phases._prompt_action = saved.prompt
            Phases._action_after_activation = saved.after
            _G.Bridge = saved_g.Bridge
            _G.Movement = saved_g.Movement
            _G.Actions = saved_g.Actions
            _G.Engagement = saved_g.Engagement
            _G.Combat = saved_g.Combat
            _G.UI_Engine = saved_g.UI_Engine
            Phases._action_mode = nil
            State.pending_decision = nil
        end)

        ---Mirror what Combat.process_defeat does to engine state when a
        ---Hazardous-terrain tick kills the mover (combat.lua:1110): the
        ---activation is torn down first, then the unit leaves State.units.
        ---@param uid string
        local function defeat_mover(uid)
            if State.current_activation and State.current_activation.unit_id == uid then
                State.current_activation = nil
            end
            State.units[uid] = nil
        end

        ---@param uid string
        ---@return string uid
        local function activated_unit(uid)
            State.add_test_unit({
                unit_id = uid,
                owner = "player1",
                position = { 0, 1, 0 },
                guid = "GUID_" .. uid,
            })
            State.current_activation = { unit_id = uid, ap = 2, skill_usage = {}, hazardous_applied = {} }
            return uid
        end

        it("hands off via _action_after_activation when the activation is gone", function()
            State.current_activation = nil

            Phases._resume_after_move("player1")

            assert.are.equal(1, calls.after, "expected the turn to hand off to the next player")
            assert.are.equal("player1", calls.after_owner)
            assert.are.equal(0, calls.prompt, "_prompt_action silently no-ops on a nil activation")
            assert.are.equal(1, calls.hide, "movement-range overlay must be cleared on handoff")
        end)

        -- Deliberately NOT a blanket pending_decision guard, unlike
        -- _action_activate's (:301). That one is safe because its only
        -- prompt-raiser (Everkeep Reliquary, :2128) chains back to
        -- _prompt_action when it resolves. The on_move_resolved chain is mixed,
        -- so the yield is opt-in via `resumes_flow` (see the spec below). A
        -- raiser that does NOT opt in — no UI_Decision.show branch, no resume
        -- path, e.g. Last Wail (effects/legacies.lua:1605) — keeps getting
        -- clobbered: losing a reaction that was never wired up beats stranding
        -- the turn on a decision the player cannot even see.
        --
        -- NOTE the decision below is an UNMARKED bare table, not the real
        -- Overwatch envelope (which now carries resumes_flow = true and is
        -- covered by "yields to a pending decision that declares resumes_flow").
        -- The type string here is incidental; what is under test is the
        -- unmarked-raiser fallback.
        it("re-prompts even when a handler left an unresumable prompt behind", function()
            activated_unit("u1")
            State.pending_decision = { type = "overwatch", unit_id = "e1", callback = function() end }

            Phases._resume_after_move("player1")

            assert.are.equal(1, calls.prompt, "an orphan prompt must not stall the activation")
            assert.are.equal(0, calls.after, "the activation is still live")
        end)

        it("move: an unmarked orphan prompt does not freeze the turn", function()
            activated_unit("u1")
            -- Shape of a non-opting-in raiser (Last Wail): raise a decision from
            -- inside on_move_resolved, omit resumes_flow, and never chain back.
            -- The real Overwatch handler DOES opt in — see the resumes_flow spec
            -- below — so this is the fallback path, not Overwatch's path.
            Events.on("on_move_resolved", function()
                State.set_pending_decision({
                    type = "overwatch",
                    unit_id = "e1",
                    callback = function() end,
                })
            end)

            Phases._action_move("u1", { 3, 1, 0 })

            assert.is_not_nil(State.current_activation, "the mover is alive; the activation is still live")
            assert.are.equal(1, calls.prompt, "the action prompt must still be raised")
            assert.are.equal(0, calls.after)
        end)

        it("re-prompts the active unit in the normal case", function()
            activated_unit("u1")

            Phases._resume_after_move("player1")

            assert.are.equal(1, calls.prompt)
            assert.are.equal(0, calls.after)
        end)

        -- Regression guard for the S22 _action_after_activation funnel fix
        -- (undo_spec.lua: "cleared via _action_after_activation funnel").
        -- The unconditional State.clear_undo() added at the top of
        -- _action_after_activation must only fire when the activation is
        -- actually over. An ordinary move that leaves the activation live
        -- never reaches _action_after_activation (calls.after stays 0 below),
        -- so undo must still be armed afterward — killing the ordinary undo
        -- feature would be a worse bug than the leak it fixes.
        it("a plain move that doesn't end the activation leaves undo armed", function()
            activated_unit("u1")
            assert.is_false(State.undo_available)

            Phases._action_move("u1", { 3, 1, 0 })

            assert.is_not_nil(State.current_activation, "the mover is alive; the activation is still live")
            assert.are.equal(0, calls.after, "_action_after_activation must not fire for a live activation")
            assert.is_true(State.undo_available, "undo must remain armed after an ordinary in-activation move")
        end)

        -- S21 Part 3 — OPT-IN yield, not a blanket pending_decision guard.
        -- A raiser that genuinely resumes the move flow (Overwatch, once it has
        -- a UI, a player_key and a callback that tail-calls _resume_after_move)
        -- marks its decision `resumes_flow = true`; the tail yields the slot to
        -- it and lets the raiser's callback re-enter. Unmarked raisers with no
        -- UI and no resume path (Last Wail, effects/legacies.lua:1605) keep
        -- today's harmless clobber — losing an unwired reaction beats freezing
        -- the turn on a prompt the player cannot see.
        it("yields to a pending decision that declares resumes_flow", function()
            activated_unit("u1")
            State.pending_decision = {
                type = "overwatch",
                unit_id = "e1",
                player_key = "player2",
                resumes_flow = true,
                callback = function() end,
            }

            Phases._resume_after_move("player1")

            assert.are.equal(0, calls.prompt, "the raiser owns the slot; its callback resumes the flow")
            assert.are.equal(0, calls.after, "the activation is still live — no handoff either")
        end)

        -- The charge tail is the one on_move_resolved call site that does NOT
        -- reach _resume_after_move on the success path: it fires the event and
        -- then runs its bundled melee attack inline. Actions.perform_attack
        -- raises a `die_roll` decision, and State.pending_decision is a single
        -- slot (state.lua:88), so the Overwatch prompt the fire just raised is
        -- overwritten before the holder can click it — the hot-seat swaps to the
        -- holder's colour and straight back, and the reaction is destroyed. The
        -- charge attack must be stashed as the continuation the raiser's
        -- callback re-enters through _resume_after_move.
        it("charge: defers its bundled attack to a resumes_flow prompt", function()
            activated_unit("u1")
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 4, 1, 0 },
                guid = "GUID_e1",
            })
            local attacks = 0
            _G.Actions.perform_attack = function(_, _, _, cb)
                attacks = attacks + 1
                cb({ valid = true })
            end
            Events.on("on_move_resolved", function()
                State.set_pending_decision({
                    type = "overwatch",
                    unit_id = "e1",
                    player_key = "player2",
                    resumes_flow = true,
                    callback = function() end,
                })
            end)

            Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

            assert.are.equal(0, attacks, "the charge attack must not overwrite the reaction prompt")
            assert.is_not_nil(State.pending_decision, "the Overwatch prompt must survive the charge tail")
            assert.are.equal("overwatch", State.pending_decision.type)

            -- The raiser resolves and re-enters the tail: the charge now lands.
            State.pending_decision = nil
            Phases._resume_after_move("player1")

            assert.are.equal(1, attacks, "the deferred charge attack must resolve once the reaction is done")
        end)

        it("charge: an unmarked orphan prompt still resolves the attack inline", function()
            activated_unit("u1")
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 4, 1, 0 },
                guid = "GUID_e1",
            })
            local attacks = 0
            _G.Actions.perform_attack = function(_, _, _, cb)
                attacks = attacks + 1
                cb({ valid = true })
            end
            -- Shape of Last Wail: no UI branch, no resume path, no opt-in.
            Events.on("on_move_resolved", function()
                State.set_pending_decision({ type = "last_wail", unit_id = "e1", callback = function() end })
            end)

            Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

            assert.are.equal(1, attacks, "an unrenderable orphan prompt must not stall the charge")
        end)

        it("charge: a deferred attack is dropped when the reaction ended the activation", function()
            activated_unit("u1")
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 4, 1, 0 },
                guid = "GUID_e1",
            })
            local attacks = 0
            _G.Actions.perform_attack = function(_, _, _, cb)
                attacks = attacks + 1
                cb({ valid = true })
            end
            Events.on("on_move_resolved", function()
                State.set_pending_decision({
                    type = "overwatch",
                    unit_id = "e1",
                    player_key = "player2",
                    resumes_flow = true,
                    callback = function() end,
                })
            end)

            Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })
            assert.are.equal(0, attacks)

            -- The Overwatch shot killed the charger: process_defeat nils the
            -- activation, so the stashed charge attack must be discarded and the
            -- seat handed off instead.
            State.pending_decision = nil
            State.units["u1"] = nil
            State.current_activation = nil
            Phases._resume_after_move("player1")

            assert.are.equal(0, attacks, "a dead charger must not still swing")
            assert.are.equal(1, calls.after, "the turn must hand off")
            assert.is_nil(Phases._move_continuation, "the stash must not leak into the next activation")
        end)

        it("still clobbers a pending decision that does not declare resumes_flow", function()
            activated_unit("u1")
            State.pending_decision = { type = "last_wail", unit_id = "e1", callback = function() end }

            Phases._resume_after_move("player1")

            assert.are.equal(1, calls.prompt, "an unrenderable orphan prompt must not freeze the turn")
            assert.are.equal(0, calls.after)
        end)

        it("move: a mover defeated by an on_move_resolved handler hands off, not freezes", function()
            activated_unit("u1")
            Events.on("on_move_resolved", function(data)
                defeat_mover(data.unit_id)
            end)

            Phases._action_move("u1", { 3, 1, 0 })

            -- Precondition: the move really reached on_move_resolved (no early
            -- validation bail-out), so the tail under test genuinely ran.
            assert.is_nil(State.units["u1"], "expected the on_move_resolved handler to have fired")
            assert.is_nil(State.current_activation)
            assert.are.equal(1, calls.after, "move must hand off when terrain kills the mover")
            assert.are.equal("player1", calls.after_owner)
            assert.are.equal(0, calls.prompt, "_prompt_action on a nil activation freezes the turn")
        end)

        it("shift: a mover defeated by an on_move_resolved handler hands off, not freezes", function()
            activated_unit("u1")
            Events.on("on_move_resolved", function(data)
                defeat_mover(data.unit_id)
            end)

            Phases._action_shift("u1", { 3, 1, 0 })

            assert.is_nil(State.units["u1"], "expected the on_move_resolved handler to have fired")
            assert.is_nil(State.current_activation)
            assert.are.equal(1, calls.after, "shift must hand off when terrain kills the mover")
            assert.are.equal("player1", calls.after_owner)
            assert.are.equal(0, calls.prompt, "_prompt_action on a nil activation freezes the turn")
        end)

        it("charge: the missing-unit early-out hands off rather than re-prompting", function()
            activated_unit("u1")
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 4, 1, 0 },
                guid = "GUID_e1",
            })
            Events.on("on_move_resolved", function(data)
                defeat_mover(data.unit_id)
            end)

            Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

            -- Precondition: we are in do_charge_attack's `not State.units[uid]`
            -- early-out with a nil activation — exactly phases.lua:1440-1450.
            assert.is_nil(State.units["u1"], "expected the on_move_resolved handler to have fired")
            assert.is_nil(State.current_activation)
            assert.are.equal(1, calls.after, "charge early-out must hand off when the charger dies en route")
            assert.are.equal("player1", calls.after_owner)
            assert.are.equal(0, calls.prompt, "_prompt_action on a nil activation freezes the turn")
        end)

        -- Undo is scoped to the current activation: Actions.end_activation
        -- clears it (actions.lua:293). When a handler defeats the mover,
        -- process_defeat nils current_activation directly, so end_activation
        -- early-returns (actions.lua:277) and never gets to clear. The snapshot
        -- _action_move pushed at :983 would then survive into the NEXT player's
        -- turn, where _prompt_action renders "Undo Last" off State.undo_available
        -- (ui.lua:3187) and Actions.undo_last_action has no seat check — one
        -- click resurrects the dead unit and rewinds the opponent's board.
        it("clears the undo snapshot when the activation ended mid-move", function()
            activated_unit("u1")
            State.push_undo()
            assert.is_true(State.undo_available)
            State.current_activation = nil

            Phases._resume_after_move("player1")

            assert.are.equal(1, calls.after)
            assert.is_false(State.undo_available, "an activation that ended can never be undone")
        end)

        it("move: a terrain kill does not leave undo armed across the seat handoff", function()
            activated_unit("u1")
            Events.on("on_move_resolved", function(data)
                defeat_mover(data.unit_id)
            end)

            Phases._action_move("u1", { 3, 1, 0 })

            assert.is_nil(State.units["u1"])
            assert.are.equal(1, calls.after)
            assert.is_false(State.undo_available, "the next player must not inherit a live undo snapshot")
        end)

        -- S21 follow-up. The three move tails are not the only resolution tails
        -- that can outlive their activation: a spell or an AP-skill can move the
        -- ACTIVE unit onto lethal Hazardous terrain, and the terrain tick now
        -- runs the full defeat pipeline, so Combat.process_defeat nils
        -- State.current_activation before the tail regains control. Both tails
        -- were bare `if State.current_activation then ... end` with no else, so
        -- nothing was raised and no seat could act — the exact freeze
        -- _resume_after_move exists to prevent.
        describe("resolution tails that outlive their activation", function()
            local saved_spells, saved_apskills

            before_each(function()
                saved_spells = _G.Spells
                saved_apskills = _G.APSkills
            end)

            after_each(function()
                _G.Spells = saved_spells
                _G.APSkills = saved_apskills
            end)

            it("spell: hands off when the resolver defeated the active unit", function()
                activated_unit("u1")
                _G.Spells = {
                    DEFINITIONS = { ["Trample Through"] = { spell_type = "channel", effect = "trample_through" } },
                    play_spell = function(_pk, _card, _targets, cb)
                        -- Trample Through moved the caster's own active unit
                        -- onto Hazardous terrain; the tick killed it.
                        defeat_mover("u1")
                        cb({ valid = true })
                    end,
                }

                Phases._action_spell("player1", "Trample Through", { "u1", { 3, 1, 0 } })

                assert.is_nil(State.current_activation)
                assert.are.equal(1, calls.after, "the spell tail must hand off, not fall through silently")
                assert.are.equal("player1", calls.after_owner)
                assert.are.equal(0, calls.prompt, "_prompt_action silently no-ops on a nil activation")
            end)

            it("spell: still drains grants and re-prompts when the activation survived", function()
                activated_unit("u1")
                _G.Spells = {
                    DEFINITIONS = { ["Battle Cry"] = { spell_type = "channel", effect = "battle_cry" } },
                    play_spell = function(_pk, _card, _targets, cb)
                        cb({ valid = true })
                    end,
                }

                Phases._action_spell("player1", "Battle Cry", {})

                assert.are.equal(1, calls.prompt, "the caster keeps the seat while the activation lives")
                assert.are.equal(0, calls.after)
            end)

            it("skill: hands off when the resolver defeated the acting unit", function()
                activated_unit("u1")
                _G.APSkills = {
                    DEFINITIONS = { Teleport = { ap_cost = 1, effect = "teleport", target_filter = "position" } },
                    get_available_skills = function()
                        return {}
                    end,
                    use_skill = function(_uid, _name, _targets, cb)
                        defeat_mover("u1")
                        cb({ valid = true })
                    end,
                }

                Phases._action_skill("u1", "Teleport", { { 3, 1, 0 } })

                assert.is_nil(State.current_activation)
                assert.are.equal(1, calls.after, "the skill tail must hand off, not fall through silently")
                assert.are.equal(
                    "player1",
                    calls.after_owner,
                    "the actor's seat has to be captured before the resolver removes the unit"
                )
                assert.are.equal(0, calls.prompt)
            end)

            it("skill: still drains grants and re-prompts when the activation survived", function()
                activated_unit("u1")
                _G.APSkills = {
                    DEFINITIONS = { Adrenaline = { ap_cost = 1, effect = "adrenaline" } },
                    get_available_skills = function()
                        return {}
                    end,
                    use_skill = function(_uid, _name, _targets, cb)
                        cb({ valid = true })
                    end,
                }

                Phases._action_skill("u1", "Adrenaline", {})

                assert.are.equal(1, calls.prompt)
                assert.are.equal(0, calls.after)
            end)
        end)

        -- S21 follow-up. A charge spends the whole 2-AP budget up front and then
        -- temporarily grants AP_COST_ATTACK back so Actions.perform_attack can
        -- spend it for the bundled melee attack. perform_attack REFUNDS that
        -- spend when the attack does not resolve, so the grant survives as a
        -- phantom 1 AP. Pre-S21 that was unreachable (the attack ran inline,
        -- immediately after a validated charge); now the attack is deferred
        -- behind a reaction prompt, and an Overwatch shot carrying Knockback can
        -- push the charger out of melee reach before it swings.
        it("charge: does not leak the temporary attack AP when the attack fizzles", function()
            activated_unit("u1")
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 4, 1, 0 },
                guid = "GUID_e1",
            })
            _G.Actions.spend_ap = function(n)
                State.current_activation.ap = State.current_activation.ap - n
                return true
            end
            -- Mirrors Actions.perform_attack's invalid-attack path: spend
            -- AP_COST_ATTACK, fail validation, refund it (actions.lua:477-502).
            _G.Actions.perform_attack = function(_, _, _, cb)
                State.current_activation.ap = State.current_activation.ap - Config.AP_COST_ATTACK
                State.current_activation.ap = State.current_activation.ap + Config.AP_COST_ATTACK
                cb({ valid = false, reason = "target no longer in melee reach" })
            end
            Events.on("on_move_resolved", function()
                State.set_pending_decision({
                    type = "overwatch",
                    unit_id = "e1",
                    player_key = "player2",
                    resumes_flow = true,
                    callback = function() end,
                })
            end)

            Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })
            assert.are.equal(0, State.current_activation.ap, "the charge itself consumes the whole budget")

            -- The holder shot, Knockback pushed the charger out of reach, and
            -- the deferred attack now fails validation.
            State.pending_decision = nil
            Phases._resume_after_move("player1")

            assert.are.equal(
                0,
                State.current_activation.ap,
                "a charge whose bundled attack fizzled must not leave a spendable action behind"
            )
        end)

        it("charge: a resolving attack still nets the normal 2 AP spend", function()
            activated_unit("u1")
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 4, 1, 0 },
                guid = "GUID_e1",
            })
            _G.Actions.spend_ap = function(n)
                State.current_activation.ap = State.current_activation.ap - n
                return true
            end
            _G.Actions.perform_attack = function(_, _, _, cb)
                State.current_activation.ap = State.current_activation.ap - Config.AP_COST_ATTACK
                cb({ valid = true })
            end

            Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

            assert.are.equal(0, State.current_activation.ap, "charge = 2 AP, attack included")
        end)

        -- S24 Stage 5 — the on_move_resolved continuations channel.
        --
        -- Converting the Hazardous move tick to async damage on its own DROPS
        -- the damage: Combat.apply_damage returns while the survive prompt is
        -- open, Events.fire returns to the emitter's tail, and the tail raises
        -- the normal action prompt OVER the survive prompt, stranding the drain
        -- (terrain.lua, apply_hazardous_damage's doc block). What makes it safe
        -- is the deferral protocol: the emitter offers `payload.continuations`,
        -- the handler defers onto it, and the emitter drains the queue BEFORE
        -- running its tail.
        --
        -- These specs drive the three real emitters. Every pre-existing spec in
        -- this file fires on_move_resolved with a bare payload, so it takes the
        -- handler's SYNC branch and proves nothing about this path.
        describe("on_move_resolved continuations channel", function()
            local queued
            local released
            local attacks

            before_each(function()
                queued = 0
                released = nil
                attacks = 0
            end)

            ---Handler shaped like the Hazardous move tick: defer onto the queue
            ---when the emitter offers one, and hold `done` so the spec controls
            ---when the drain resumes. Returns nothing when no queue is offered,
            ---which is exactly what the sync fallback looks like.
            ---
            ---⚠️ SCOPE, stated honestly (S24 Stage 5 adversarial pass). This is a
            ---STAND-IN, and the specs below that hand-roll a
            ---`set_pending_decision{ type = "persist" }` are proving the
            ---PROTOCOL -- that the emitter defers, drains once, and runs its tail
            ---exactly once afterwards -- NOT that Persist is reachable here.
            ---
            ---At these three emitters it is not, and cannot be: `_action_move`,
            ---`_action_charge_execute` and `_action_shift` all move the ACTIVE
            ---unit, which `Actions.begin_activation` exhausted at activation
            ---START (actions.lua:153), and Persist costs an exhaust. A real
            ---Persist prompt is unproducible on a self-move. What these sites
            ---genuinely unlock is PROTECTION (a refreshed ALLY absorbing for the
            ---mover).
            ---
            ---The reachability claim itself is carried by
            ---`spec/actions_spec.lua`'s granted-move spec, which drives the real
            ---emitter -> real Terrain handler -> real Persist skill, because
            ---there the moving ally is NOT the activating unit. Do not read these
            ---specs as evidence for that claim.
            ---@param on_run fun()|nil Work to run inside the continuation
            local function defer_on_move(on_run)
                Events.on("on_move_resolved", function(data)
                    if not data.continuations then
                        return
                    end
                    queued = queued + 1
                    table.insert(data.continuations, function(done)
                        if on_run then
                            on_run()
                        end
                        released = done
                    end)
                end)
            end

            ---Same shape, but the continuation resolves INLINE. That is the
            ---dangerous case: the terminal — and therefore the emitter's whole
            ---tail — executes from inside the drain's advance-on-failure pcall.
            local function defer_on_move_inline()
                Events.on("on_move_resolved", function(data)
                    if not data.continuations then
                        return
                    end
                    queued = queued + 1
                    table.insert(data.continuations, function(done)
                        done()
                    end)
                end)
            end

            ---Shape of the Overwatch reaction: raised INLINE during the fire,
            ---marked resumes_flow so the emitter yields the slot to it.
            local function raise_overwatch()
                State.set_pending_decision({
                    type = "overwatch",
                    unit_id = "e1",
                    player_key = "player2",
                    resumes_flow = true,
                    callback = function() end,
                })
            end

            ---Shape of the Persist reaction the queued hazard tick raises.
            local function raise_persist()
                State.set_pending_decision({
                    type = "persist",
                    unit_id = "u1",
                    player_key = "player1",
                    callback = function() end,
                })
            end

            ---Stand up the charge target and count the bundled attack, which is
            ---the charge tail's observable terminal.
            local function charge_target()
                State.add_test_unit({
                    unit_id = "e1",
                    owner = "player2",
                    position = { 4, 1, 0 },
                    guid = "GUID_e1",
                })
                _G.Actions.perform_attack = function(_, _, _, cb)
                    attacks = attacks + 1
                    cb({ valid = true })
                end
            end

            -- ---------- move ----------

            it("move: offers the queue and holds its tail until the drain finishes", function()
                activated_unit("u1")
                defer_on_move()

                Phases._action_move("u1", { 3, 1, 0 })

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.are.equal(0, calls.prompt, "the tail must not run while a continuation is outstanding")
                assert.is_function(released, "the drain must be open, waiting on done()")

                released()

                assert.are.equal(1, calls.prompt, "the tail runs exactly once, after the drain")
                assert.are.equal(0, calls.after, "the activation is still live")
            end)

            it("move: a continuation that resolves inline runs the tail exactly once", function()
                activated_unit("u1")
                defer_on_move_inline()

                Phases._action_move("u1", { 3, 1, 0 })

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.are.equal(1, calls.prompt, "an inline continuation must not double-run the tail")
            end)

            -- FAILURE MODE A, the double-tail. The drain is advance-on-failure,
            -- so a throw in the tail is swallowed and would otherwise re-advance
            -- the drain into a second terminal: double prompt, double handoff,
            -- double clear_undo (the S19 shape).
            it("move: a throw in the tail does not re-advance the drain into a second run", function()
                activated_unit("u1")
                local tail_runs = 0
                Phases._prompt_action = function()
                    tail_runs = tail_runs + 1
                    error("tail blew up")
                end
                defer_on_move_inline()

                Phases._action_move("u1", { 3, 1, 0 })

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.are.equal(1, tail_runs, "advance-on-failure must not re-run a tail that already threw")
            end)

            -- The same pin from the other direction: what gets stashed behind
            -- the Overwatch yield is the DRAIN, and re-entering it must not
            -- replay the tail.
            it("move: the stashed drain is one-shot", function()
                activated_unit("u1")
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)

                Phases._action_move("u1", { 3, 1, 0 })

                local stashed = Phases._move_continuation
                assert.is_function(stashed, "the DRAIN must be stashed, not the bare tail")
                -- _resume_after_move pops the stash before invoking it; do the
                -- same so the tail's own _resume_after_move does not find it
                -- again (which would recurse straight back into this drain).
                Phases._move_continuation = nil
                State.pending_decision = nil

                stashed()
                assert.are.equal(1, calls.prompt)
                stashed()
                assert.are.equal(1, calls.prompt, "a re-entered drain must not double-prompt")
            end)

            -- Two claimants on the single decision slot in ONE fire: Overwatch
            -- raises inline, the hazard tick defers. Draining immediately would
            -- put Persist over the live Overwatch prompt — the same clobber the
            -- yield exists to prevent, one layer up.
            it("move: an inline Overwatch prompt is not clobbered by the drain", function()
                activated_unit("u1")
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)
                defer_on_move(raise_persist)

                Phases._action_move("u1", { 3, 1, 0 })

                assert.are.equal(1, queued)
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("overwatch", State.pending_decision.type, "Overwatch must keep the slot")
                assert.is_nil(released, "the queue must stay untouched until the reaction chain ends")
                assert.are.equal(0, calls.prompt)

                -- Overwatch resolves; its callback re-enters _resume_after_move,
                -- which pops the drain.
                State.pending_decision = nil
                Phases._resume_after_move("player1")

                assert.is_not_nil(State.pending_decision, "the deferred hazard reaction now gets the slot")
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal(0, calls.prompt, "the action prompt must not clobber Persist")

                State.pending_decision = nil
                released()

                assert.are.equal(1, calls.prompt, "the tail runs once the whole chain resolves")
            end)

            -- ---------- shift ----------

            it("shift: offers the queue and holds its tail until the drain finishes", function()
                activated_unit("u1")
                defer_on_move()

                Phases._action_shift("u1", { 3, 1, 0 })

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.are.equal(0, calls.prompt, "the tail must not run while a continuation is outstanding")
                assert.is_function(released)

                released()

                assert.are.equal(1, calls.prompt, "the tail runs exactly once, after the drain")
            end)

            it("shift: a continuation that resolves inline runs the tail exactly once", function()
                activated_unit("u1")
                defer_on_move_inline()

                Phases._action_shift("u1", { 3, 1, 0 })

                assert.are.equal(1, queued)
                assert.are.equal(1, calls.prompt, "an inline continuation must not double-run the tail")
            end)

            it("shift: a throw in the tail does not re-advance the drain into a second run", function()
                activated_unit("u1")
                local tail_runs = 0
                Phases._prompt_action = function()
                    tail_runs = tail_runs + 1
                    error("tail blew up")
                end
                defer_on_move_inline()

                Phases._action_shift("u1", { 3, 1, 0 })

                assert.are.equal(1, queued)
                assert.are.equal(1, tail_runs, "advance-on-failure must not re-run a tail that already threw")
            end)

            it("shift: the stashed drain is one-shot", function()
                activated_unit("u1")
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)

                Phases._action_shift("u1", { 3, 1, 0 })

                local stashed = Phases._move_continuation
                assert.is_function(stashed, "the DRAIN must be stashed, not the bare tail")
                Phases._move_continuation = nil
                State.pending_decision = nil

                stashed()
                assert.are.equal(1, calls.prompt)
                stashed()
                assert.are.equal(1, calls.prompt, "a re-entered drain must not double-prompt")
            end)

            it("shift: an inline Overwatch prompt is not clobbered by the drain", function()
                activated_unit("u1")
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)
                defer_on_move(raise_persist)

                Phases._action_shift("u1", { 3, 1, 0 })

                assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type)
                assert.is_nil(released)

                State.pending_decision = nil
                Phases._resume_after_move("player1")

                assert.are.equal("persist", State.pending_decision and State.pending_decision.type)
                assert.are.equal(0, calls.prompt, "the action prompt must not clobber Persist")

                State.pending_decision = nil
                released()

                assert.are.equal(1, calls.prompt)
            end)

            -- ---------- charge (the NESTED yield) ----------
            --
            -- Charge already yielded once, around its bundled attack. The drain
            -- slots in FRONT of that: Overwatch first, then the hazard drain,
            -- then do_charge_attack — which raises its own die_roll decision
            -- through Actions.perform_attack, a third claimant on the slot.

            it("charge: offers the queue and holds its bundled attack until the drain finishes", function()
                activated_unit("u1")
                charge_target()
                defer_on_move()

                Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.are.equal(0, attacks, "the charge must not swing while a continuation is outstanding")
                assert.is_function(released)

                released()

                assert.are.equal(1, attacks, "the bundled attack lands exactly once, after the drain")
                assert.is_nil(Phases._action_mode, "the tail still clears the action mode")
            end)

            it("charge: a continuation that resolves inline runs the tail exactly once", function()
                activated_unit("u1")
                charge_target()
                defer_on_move_inline()

                Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

                assert.are.equal(1, queued)
                assert.are.equal(1, attacks, "an inline continuation must not double-run the charge tail")
            end)

            it("charge: a throw in the tail does not re-advance the drain into a second run", function()
                activated_unit("u1")
                charge_target()
                _G.Actions.perform_attack = function()
                    attacks = attacks + 1
                    error("charge attack blew up")
                end
                defer_on_move_inline()

                Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

                assert.are.equal(1, queued)
                assert.are.equal(1, attacks, "advance-on-failure must not re-run a tail that already threw")
            end)

            it("charge: the stashed drain is one-shot", function()
                activated_unit("u1")
                charge_target()
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)

                Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

                local stashed = Phases._move_continuation
                assert.is_function(stashed, "the DRAIN must be stashed, not the bare charge attack")
                Phases._move_continuation = nil
                State.pending_decision = nil

                stashed()
                assert.are.equal(1, attacks)
                stashed()
                assert.are.equal(1, attacks, "a re-entered drain must not swing twice")
            end)

            it("charge: an inline Overwatch prompt is not clobbered by the drain", function()
                activated_unit("u1")
                charge_target()
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)
                defer_on_move(raise_persist)

                Phases._action_charge_execute("u1", "e1", { 3, 1, 0 })

                assert.are.equal(1, queued)
                assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type)
                assert.are.equal(0, attacks, "the charge attack must not overwrite the reaction prompt")
                assert.is_nil(released, "the queue must stay untouched until the reaction chain ends")

                State.pending_decision = nil
                Phases._resume_after_move("player1")

                assert.are.equal("persist", State.pending_decision and State.pending_decision.type)
                assert.are.equal(0, attacks, "the charge attack must not overwrite Persist either")

                State.pending_decision = nil
                released()

                assert.are.equal(1, attacks, "the bundled attack lands once the whole chain resolves")
            end)

            -- Decision 1's accepted consequence: a queued continuation may
            -- legitimately NEVER run (here the Overwatch shot killed the mover,
            -- so _resume_after_move drops the stashed drain). Nothing may hold
            -- state that only done() releases, and no residue may leak into the
            -- next seat.
            it("move: a dropped drain leaves no residue behind", function()
                activated_unit("u1")
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)
                defer_on_move(raise_persist)

                Phases._action_move("u1", { 3, 1, 0 })
                assert.are.equal(1, queued)

                -- The Overwatch shot killed the mover: process_defeat nils the
                -- activation before the reaction callback returns.
                State.pending_decision = nil
                defeat_mover("u1")
                Phases._resume_after_move("player1")

                assert.is_nil(released, "the dropped continuation never ran, so nothing may await done()")
                assert.is_nil(State.pending_decision, "no prompt may be left on screen")
                assert.are.equal(0, #State._decision_queue)
                assert.is_false(State._draining_decision_queue)
                assert.is_nil(Phases._move_continuation, "the stash must not leak into the next activation")
                assert.are.equal(1, calls.after, "the turn hands off")
                assert.are.equal(0, calls.prompt)
            end)
        end)
    end)
end)

-- =========================================================
-- S25 Stage C: D6 (attachments onto a unit DEPLOYED engaged, game_rules.md:138)
-- and D7 (the deploy-phase ally<->ally attachment swap, game_rules.md:141).
--
-- A SIBLING describe with its own requires, deliberately:
--
--   * describe("Phases") above replaces _G.EffectRegistry with a recorder in
--     its deploy-equip block. D7's execute path has to move real attachments
--     through the real EffectRegistry, because a recorder that returns `true`
--     unconditionally lets a ONE-WAY transfer pass the exchange test -- which
--     is precisely the bug the design has to avoid.
--   * These specs use the REAL Engagement module with REAL positions rather
--     than stubbing is_engaged. A stubbed is_engaged cannot see the thing D6
--     actually turns on: Engagement._engaged_pairs is a CACHE and nothing in
--     the deploy path refreshed it, so the old "not engaged" filter was
--     measuring LAST round's board and passing this round's engaged units
--     through by accident.
--
-- Requires sit in this describe's body (not at file scope) so --shuffle cannot
-- run this block before the modules it needs are loaded.
-- =========================================================

describe("Phases deploy attachments (S25 Stage C: D6 / D7)", function()
    require("config")
    require("state")
    require("events")
    require("hud_compat")
    require("phases")
    require("movement")
    require("engagement")
    require("effects.registry")
    -- S234: the swap's attachment and hand-over / exchange picks are raised
    -- through Templates.ability_choice.
    require("effects.templates")

    local saved_bridge, saved_ui_engine, saved_print, saved_equip

    -- Base radii for the rim stub below, keyed by GUID (State.add_test_unit
    -- writes "guid_<unit_id>"). EMPTY by default and refilled in before_each,
    -- so every spec in this block that does not opt in keeps a 0" base -- i.e.
    -- the centre-to-centre reading its positions were written for. Only the
    -- rim spec fills it, which is the one place the two readings must disagree.
    local swap_radius = {}

    ---bridge.lua's Bridge.get_base_radius, in miniature.
    ---@param guid string|nil
    ---@return number
    local function stub_base_radius(guid)
        return (guid and swap_radius[guid]) or 0
    end

    ---bridge.lua's Bridge.within_rim: BOTH base radii come off the centre
    ---distance, clamped at 0, with the same 0.001" float-jitter epsilon
    ---(bridge.lua's rim_distance_inches / within_rim). Present at all so that
    ---Movement.is_within takes its rim branch (movement.lua:250-253) instead of
    ---falling back to centres -- without it these specs measure centre distance
    ---and call it rim distance.
    ---@param uid_a string
    ---@param uid_b string
    ---@param range_inches number
    ---@return boolean
    local function stub_within_rim(uid_a, uid_b, range_inches)
        local ua = State.units[uid_a]
        local ub = State.units[uid_b]
        if not ua or not ub or not ua.position or not ub.position then
            return false
        end
        local centre = Movement.to_inches(Movement.distance(ua.position, ub.position))
        local rim = math.max(0, centre - stub_base_radius(ua.guid) - stub_base_radius(ub.guid))
        return rim <= range_inches + 0.001
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()

        _G.CARD_DB = _G.CARD_DB or {}
        _G.CARD_DB["D67Unit"] = { card_type = "unit", echo_cost = 1, rank = "basic", name = "D67Unit" }
        _G.CARD_DB["D67ItemA"] = { card_type = "attachment", echo_cost = 1, name = "D67ItemA" }
        _G.CARD_DB["D67ItemB"] = { card_type = "attachment", echo_cost = 1, name = "D67ItemB" }
        _G.CARD_DB["D67ItemC"] = { card_type = "attachment", echo_cost = 1, name = "D67ItemC" }
        _G.CARD_DB["D67Relic"] = { card_type = "relic", echo_cost = 1, name = "D67Relic" }

        -- REAL rim arithmetic (G6). Production runs on Bridge.within_rim, which
        -- subtracts BOTH base radii; a stub without it sends Movement.is_within
        -- down the centre-to-centre fallback, and then a raw
        -- `Movement.distance(...) <= Movement.to_tts(1)` in phases.lua reads
        -- identically to the rim form -- which is how the swap-range check went
        -- unmeasured. Every base is 0" wide unless a spec says otherwise, so
        -- the positions written below are still the inches they assert on.
        swap_radius = {}
        saved_bridge = _G.Bridge
        _G.Bridge = {
            hide_reinforcement_anchors = function() end,
            show_attack_target_buttons = function() end,
            clear_unit_buttons = function() end,
            return_bid_card_to_hand = function() end,
            move_card_to_attachment_slot = function() end,
            get_base_radius = stub_base_radius,
            within_rim = stub_within_rim,
            get_deployable_cards = function()
                return {}
            end,
        }
        saved_ui_engine = _G.UI_Engine
        _G.UI_Engine = { update = function() end }
        saved_print = _G.printToAll
        _G.printToAll = function() end
        saved_equip = EffectRegistry.equip_attachment

        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "item_equip",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = false, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        State._decision_auto_resolver = nil
    end)

    after_each(function()
        EffectRegistry.equip_attachment = saved_equip
        _G.Bridge = saved_bridge
        _G.UI_Engine = saved_ui_engine
        _G.printToAll = saved_print
        _G.CARD_DB["D67Unit"] = nil
        _G.CARD_DB["D67ItemA"] = nil
        _G.CARD_DB["D67ItemB"] = nil
        _G.CARD_DB["D67ItemC"] = nil
        _G.CARD_DB["D67Relic"] = nil
    end)

    ---Seed one unit through the sanctioned test path.
    ---@param uid string
    ---@param owner string
    ---@param opts table|nil
    ---@return string
    local function seed(uid, owner, opts)
        opts = opts or {}
        return State.add_test_unit({
            unit_id = uid,
            owner = owner,
            card_name = opts.card_name or "D67Unit",
            position = opts.position or { 0, 1, 0 },
            attachments = opts.attachments or {},
            skills = opts.skills or {},
            deployed_this_round = opts.deployed_this_round or false,
        })
    end

    ---@param list table[]
    ---@return table<string, boolean>
    local function id_set(list)
        local ids = {}
        for _, e in ipairs(list) do
            ids[e.unit_id] = true
        end
        return ids
    end

    -- =====================================================
    -- D6 -- the engagement predicate
    -- =====================================================

    describe("D6 equip targets", function()
        it("offers an own unit DEPLOYED engaged this phase (FAQ game_rules.md:138)", function()
            local fresh = seed("d67_fresh", "player1", { deployed_this_round = true })
            seed("d67_foe", "player2", { position = { 0.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(fresh), "precondition: the unit really is engaged")

            local got = Phases._get_equip_targets("player1", "D67ItemA", { deploy_phase = true })
            assert.is_true(
                id_set(got)[fresh],
                "the FAQ allows attachments on a unit DEPLOYED engaged -- it must be offered"
            )
        end)

        it("still refuses an own unit that was engaged from a PREVIOUS round", function()
            local old = seed("d67_old", "player1", { deployed_this_round = false })
            seed("d67_foe", "player2", { position = { 0.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(old), "precondition: the unit really is engaged")

            local got = Phases._get_equip_targets("player1", "D67ItemA", { deploy_phase = true })
            assert.is_nil(
                id_set(got)[old],
                "the relaxation is (deployed this phase) OR (not engaged) -- not 'drop the engagement filter'"
            )
        end)

        -- 🔴 The flag must be OPT-IN. Phases._get_reforge_targets is built on
        -- _get_equip_targets and runs during the ACTION phase, where
        -- deployed_this_round is still true for anything deployed that round.
        -- A bare `deployed_this_round or not engaged` silently lets Reforge
        -- equip engaged units.
        it("without opts.deploy_phase refuses the deployed-this-round engaged unit too", function()
            local fresh = seed("d67_fresh", "player1", { deployed_this_round = true })
            seed("d67_foe", "player2", { position = { 0.5, 1, 0 } })
            Engagement.update()

            local got = Phases._get_equip_targets("player1", "D67ItemA")
            assert.is_nil(id_set(got)[fresh], "the base helper keeps the strict filter for every non-deploy caller")
        end)

        it("Reforge (action phase) never sees the relaxation", function()
            local fresh = seed("d67_fresh", "player1", { deployed_this_round = true, position = { 0, 1, 0 } })
            seed("d67_foe", "player2", { position = { 0.5, 1, 0 } })
            local caster = seed("d67_caster", "player1", { position = { 3, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(fresh), "precondition: the reforge target is engaged")
            assert.is_false(Engagement.is_engaged(caster), "precondition: the caster is not")

            local got = Phases._get_reforge_targets(caster, "D67ItemA", 6)
            assert.is_nil(
                id_set(got)[fresh],
                "Reforge must not inherit the deploy-phase relaxation -- deployed_this_round is STILL true "
                    .. "during the action phase of the round a unit was deployed"
            )
        end)

        -- 🔴 THE ONE THAT MATTERS. Engagement._engaged_pairs is a cache
        -- refreshed only by Engagement.update(), and nothing in the deploy path
        -- called it (phases.lua's start_action_phase documents the same gap for
        -- the action phase). So the pre-D6 "not engaged" filter was reading
        -- LAST round's board: a unit engaged this phase passed it by accident,
        -- and a unit engaged last round was excluded for a reason that had
        -- nothing to do with where it now stands.
        --
        -- Stubbing is_engaged cannot express any of that, which is why this
        -- spec uses the real module and real positions.
        it("the equip sub-phase REFRESHES the engagement cache", function()
            local old = seed("d67_old", "player1", { deployed_this_round = false })
            seed("d67_foe", "player2", { position = { 0.5, 1, 0 } })
            State.players.player1.hand = { "D67ItemA" }

            -- The state EVERY deploy phase is actually in: units have moved,
            -- the cache has not been rebuilt.
            assert.is_false(Engagement.is_engaged(old), "precondition: the stale cache reports the unit as free")
            assert.are.equal(
                1,
                #Phases._get_equip_targets("player1", "D67ItemA", { deploy_phase = true }),
                "precondition: off a stale cache the engagement filter is vacuous -- it offers the engaged unit"
            )

            Phases._prompt_deploy_equip("player1")

            assert.is_true(
                Engagement.is_engaged(old),
                "the equip sub-phase must call Engagement.update() -- nothing else in the deploy path does, so "
                    .. "without it the engagement filter measures last round"
            )
            assert.are.equal(
                0,
                #Phases._get_equip_targets("player1", "D67ItemA", { deploy_phase = true }),
                "and only a fresh cache can exclude a unit engaged since LAST round"
            )
        end)

        it("the deploy-phase target picker passes the flag", function()
            local fresh = seed("d67_fresh", "player1", { deployed_this_round = true })
            seed("d67_foe", "player2", { position = { 0.5, 1, 0 } })
            State.players.player1.hand = { "D67ItemA" }
            State.players.player1.echo = 5
            -- Primed by hand: this entry point does NOT refresh the cache (the
            -- sub-phase prompt above it does), and with a stale-empty cache the
            -- assertion below would pass whether or not the flag is passed.
            Engagement.update()
            assert.is_true(Engagement.is_engaged(fresh), "precondition: only opts.deploy_phase can offer this unit")

            Phases._prompt_deploy_equip_target("player1", "D67ItemA", nil)

            assert.are.equal("deploy_equip_target", State.pending_decision and State.pending_decision.type)
            assert.is_true(
                id_set(State.pending_decision.context.valid_targets)[fresh],
                "_prompt_deploy_equip_target is the ONLY caller allowed to pass opts.deploy_phase"
            )
        end)
    end)

    -- =====================================================
    -- The pre-existing gap in the same helper: `local _ = relic_count`
    -- =====================================================

    describe("attachment slot caps", function()
        it("refuses a second relic (the counted-then-discarded relic_count)", function()
            seed("d67_r", "player1", { attachments = { "D67Relic" } })
            local got = Phases._get_equip_targets("player1", "D67Relic")
            assert.are.equal(
                0,
                #got,
                "the helper counted relics and threw the count away (`local _ = relic_count`), so the 1-relic "
                    .. "cap was enforced only downstream -- and the swap path does not route through downstream"
            )
        end)

        it("still allows a relic on an item-full unit (1 item + 1 relic is legal)", function()
            seed("d67_i", "player1", { attachments = { "D67ItemA" } })
            local got = Phases._get_equip_targets("player1", "D67Relic")
            assert.are.equal(
                1,
                #got,
                "the other half of the same bug: the ITEM cap must not gate a RELIC (registry.lua:641)"
            )
        end)
    end)

    -- =====================================================
    -- D7 -- the ally <-> ally swap
    -- =====================================================

    describe("D7 attachment swap", function()
        ---Two allies 0.5" apart, each holding one item -- the case a one-way
        ---transfer primitive cannot resolve in either order.
        ---@return string a, string b
        local function seed_pair()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 }, attachments = { "D67ItemB" } })
            return a, b
        end

        it("does NOT auto-skip the sub-phase when the hand is empty but a swap is available", function()
            seed_pair()
            State.players.player1.hand = {}

            Phases._prompt_deploy_equip("player1")

            assert.is_not_nil(
                State.pending_decision,
                "a swap needs no card in hand -- the zero-attachments auto-skip used to end the turn here"
            )
            assert.are.equal("deploy_equip_select", State.pending_decision.type)
            assert.is_true(State.pending_decision.context.can_swap)
        end)

        it("still hands the turn off when there is neither a card to play nor a swap to make", function()
            seed("d67_lonely", "player1", {})
            State.players.player1.hand = {}

            Phases._prompt_deploy_equip("player1")

            assert.are.equal(
                "deploy_select",
                State.pending_decision and State.pending_decision.type,
                "an empty prompt is still dead UX -- the auto-skip must survive"
            )
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        -- `has_attachment` has NO reader today (grep: phases.lua writes it,
        -- spec/ui_spec.lua fixtures set it, nothing branches on it) -- so this
        -- spec is a contract for ui.lua, not a description of live wiring.
        -- The prompt text is unconditional: "Drop an attachment from your hand
        -- to equip a friendly unit", told to a player holding nothing.
        --
        -- The after_action re-prompt above makes that worse, and makes the
        -- field load-bearing rather than decorative: `can_swap = false,
        -- has_attachment = false` is now a REACHABLE prompt state (it was
        -- unreachable while the auto-skip owned it), and in that state the only
        -- true sentence on the panel is the Done Equipping button.
        it("tells the prompt what the player can actually do -- both flags, both directions", function()
            local a, b = seed_pair()
            State.players.player1.hand = {}

            Phases._prompt_deploy_equip("player1")
            local ctx = State.pending_decision.context
            assert.is_false(ctx.has_attachment, "an empty hand: nothing to drop")
            assert.is_true(ctx.can_swap, "but a swap is available, which is why the prompt is up at all")

            State.players.player1.hand = { "D67ItemC" }
            Phases._deploy_swap_execute("player1", a, b)
            ctx = State.pending_decision.context
            assert.is_true(ctx.has_attachment, "an attachment in hand is what the drop instruction is about")
            assert.is_false(ctx.can_swap, "and the swap is spent, so no Swap button may be offered")

            State.players.player1.hand = {}
            Phases._prompt_deploy_equip("player1", { after_action = true })
            ctx = State.pending_decision.context
            assert.is_false(
                ctx.has_attachment,
                "the state the after_action re-prompt newly makes reachable: nothing to drop AND nothing to "
                    .. "swap. ui.lua must not print 'Drop an attachment from your hand' here"
            )
            assert.is_false(ctx.can_swap)
        end)

        it("the Swap choice opens the source picker", function()
            seed_pair()
            State.players.player1.hand = {}
            Phases._prompt_deploy_equip("player1")

            State.resolve_decision({ swap = true })

            assert.are.equal("deploy_swap_source", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
        end)

        it("exchanges both items in one step -- neither unit has a free slot first", function()
            local a, b = seed_pair()

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.same({ "D67ItemB" }, State.units[a].attachments)
            assert.are.same(
                { "D67ItemA" },
                State.units[b].attachments,
                "both unequips must precede both equips: a one-way transfer primitive stalls here, because "
                    .. "whichever item moves first meets a full slot on the far side"
            )
        end)

        it("debits no echo", function()
            local a, b = seed_pair()
            State.players.player1.echo = 7

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.equal(7, State.players.player1.echo, "a swap plays no card, so it costs nothing")
        end)

        it("records the once-per-phase ledger on State.deploy_state", function()
            local a, b = seed_pair()

            Phases._deploy_swap_execute("player1", a, b)

            -- S27 B4 re-keyed the ledger on the attachment's bound card GUID,
            -- with "name:<card name>" as the fallback. seed_pair() equips
            -- through State.add_test_unit, which binds nothing, so these two
            -- take the fallback -- and the prefix is what keeps a card name out
            -- of the same namespace as a 6-character TTS GUID.
            local ledger = State.deploy_state.swapped and State.deploy_state.swapped.player1 or {}
            assert.is_true(ledger["name:D67ItemA"], "the swapped card must be locked for the rest of the deploy phase")
            assert.is_true(ledger["name:D67ItemB"])
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "both units' only attachments are spent, so there is nothing left to swap"
            )
        end)

        it("the ledger dies with State.deploy_state -- no new reset site", function()
            local a, b = seed_pair()
            Phases._deploy_swap_execute("player1", a, b)
            State.deploy_state.done.player2 = true

            Phases._deploy_player_done("player1")

            assert.is_nil(State.deploy_state, "deploy_state is already nilled when both players finish")
        end)

        -- 🔴 D6 allows an engaged-on-deployment unit to be GIVEN an
        -- attachment. The very next FAQ line forbids that same unit from
        -- SWAPPING. The relaxation must not leak across.
        it("refuses engaged units, including one deployed engaged this phase", function()
            local a = seed("d67_a", "player1", {
                position = { 0, 1, 0 },
                attachments = { "D67ItemA" },
                deployed_this_round = true,
            })
            local b = seed("d67_b", "player1", {
                position = { 0.5, 1, 0 },
                attachments = { "D67ItemB" },
                deployed_this_round = true,
            })
            seed("d67_foe", "player2", { position = { 0.2, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(a), "precondition: the enemy engages a")

            assert.are.equal(
                0,
                #Phases._get_swap_partners("player1", a),
                "an engaged unit CANNOT swap (game_rules.md:139), whatever D6 lets it receive"
            )
            assert.is_nil(id_set(Phases._get_swap_sources("player1"))[a])
            assert.is_nil(id_set(Phases._get_swap_partners("player1", b))[a])
        end)

        -- 🔴 The two readings must DISAGREE here, or this spec measures nothing.
        -- `near` stands 1.8" away centre-to-centre with a 0.5" base on each
        -- side: 0.8" of rim (in) against 1.8" of centre (out). Swap the check
        -- for the raw `Movement.distance(a.position, b.position) <=
        -- Movement.to_tts(1)` that G6 forbids and `near` drops out of the
        -- partner list.
        --
        -- Positions alone cannot pin this: rim distance is never GREATER than
        -- centre distance, so no partner can be centre-legal and rim-illegal --
        -- `far` can only catch a range check that vanished entirely. `near`
        -- also catches the other classic miss, subtracting ONE radius instead
        -- of both (1.3" > 1", so it would be refused as well).
        --
        -- This is a live behaviour question, not a style point: in production
        -- both standees fall back to bridge.lua's FALLBACK_BASE_RADIUS_INCHES
        -- (0.75") when the model is unreadable, so 1.5" comes off every real
        -- measurement. Two standees 2" apart at the centres are legally within
        -- 1" of each other, and a centre reading silently refuses them a swap.
        it('measures 1" rim-to-rim through Movement.is_within', function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local near = seed("d67_near", "player1", { position = { 1.8, 1, 0 }, attachments = { "D67ItemB" } })
            -- No base at all on `far`: 2.4" - 0.5" - 0" leaves 1.9" of rim.
            local far = seed("d67_far", "player1", { position = { 2.4, 1, 0 }, attachments = { "D67ItemB" } })
            swap_radius["guid_" .. a] = 0.5
            swap_radius["guid_" .. near] = 0.5

            assert.is_true(
                Movement.to_inches(Movement.distance(State.units[a].position, State.units[near].position)) > 1,
                'precondition: the CENTRES are outside 1", so a centre-to-centre reading cannot pass this'
            )

            local partners = id_set(Phases._get_swap_partners("player1", a))
            assert.is_true(
                partners[near],
                'two 0.5" bases whose centres are 1.8" apart have 0.8" of rim between them -- measuring '
                    .. "centres refuses a swap the rules allow"
            )
            assert.is_nil(partners[far], 'the rules say within 1" -- and G6 says measure it with Movement.is_within')
        end)

        it("refuses a Clumsy partner", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local clumsy = seed("d67_clumsy", "player1", {
                position = { 0.5, 1, 0 },
                skills = { { name = "Clumsy", level = 1 } },
            })

            assert.is_nil(id_set(Phases._get_swap_partners("player1", a))[clumsy])
        end)

        it("refuses a swap that would break a slot cap", function()
            -- Legal control: a gives an item + a relic, b gives its item. Both
            -- sides end on 1 item + 1 relic or fewer.
            local a = seed("d67_a", "player1", {
                position = { 0, 1, 0 },
                attachments = { "D67ItemA", "D67Relic" },
            })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 }, attachments = { "D67ItemB" } })
            assert.is_true(id_set(Phases._get_swap_partners("player1", a))[b], "1 item + 1 relic each way is legal")

            -- S234 (changed deliberately): b holding TWO items via Man-at-Arms
            -- against a's cap of one used to be the illegal case, because the
            -- whole-set exchange handed a both. At attachment granularity a
            -- trades ONE item for one of b's, which is legal.
            State.units[a].attachments = { "D67ItemA" }
            State.units[b].attachments = { "D67ItemB", "D67ItemC" }
            State.units[b].skills = { { name = "Man-at-Arms", level = 1 } }
            assert.is_true(
                id_set(Phases._get_swap_partners("player1", a))[b],
                "a trades its one item for one of b's: both stay inside their caps"
            )
            -- The cap now refuses only when b is full and has nothing of the
            -- same kind still free to exchange (both of its items are spent).
            State.deploy_state.swapped.player1["name:D67ItemB"] = true
            State.deploy_state.swapped.player1["name:D67ItemC"] = true
            assert.is_nil(
                id_set(Phases._get_swap_partners("player1", a))[b],
                "b has no room for a's item and nothing of the same kind left to give back -- refuse it BEFORE "
                    .. "unequipping anything, because a half-applied swap is worse than a refused one"
            )
        end)

        -- The cap check at the head of _deploy_swap_execute is defence in
        -- depth: the picker callbacks re-validate against the target list
        -- CAPTURED when the prompt went up, so a board that changed while the
        -- prompt was on screen can still deliver an illegal pair to the
        -- executor. Reached directly here, because through the pickers it is
        -- unreachable by construction.
        --
        -- Asserting the ATTACHMENTS here would pass either way -- the rollback
        -- restores the same lists a refusal never disturbs. What the pre-check
        -- uniquely buys is that nothing is touched at all: no unequip, no
        -- equip, and therefore no on_item_equipped fired and no skill
        -- granted-then-ungranted on units whose loadout never changed. So count
        -- the calls, not the outcome.
        it("refuses an impossible swap BEFORE touching either unit's attachments", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local b = seed("d67_b", "player1", {
                position = { 0.5, 1, 0 },
                attachments = { "D67ItemB", "D67ItemC" },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            -- S234 (changed deliberately): one-for-one item trades are legal
            -- now, so the impossible case is b full with both items spent.
            State.deploy_state.swapped.player1["name:D67ItemB"] = true
            State.deploy_state.swapped.player1["name:D67ItemC"] = true
            local touches = 0
            local saved_unequip = EffectRegistry.unequip_attachment
            EffectRegistry.equip_attachment = function(uid, name)
                touches = touches + 1
                return saved_equip(uid, name)
            end
            EffectRegistry.unequip_attachment = function(uid, name)
                touches = touches + 1
                return saved_unequip(uid, name)
            end

            Phases._deploy_swap_execute("player1", a, b)
            EffectRegistry.unequip_attachment = saved_unequip

            assert.are.equal(
                0,
                touches,
                "a cannot hold two items, so the swap is impossible -- unequipping into a rollback churns "
                    .. "on_item_equipped and the skill grants of three attachments for nothing"
            )
            assert.are.same({ "D67ItemA" }, State.units[a].attachments)
            assert.are.same({ "D67ItemB", "D67ItemC" }, State.units[b].attachments)
            local ledger = State.deploy_state.swapped and State.deploy_state.swapped.player1 or {}
            assert.is_nil(
                ledger[Phases._swap_ledger_key(State.units[a], 1)],
                "a refused swap must not consume the once-per-phase right"
            )
        end)

        it("rolls back completely when the second equip fails", function()
            local a, b = seed_pair()
            local calls = 0
            EffectRegistry.equip_attachment = function(uid, name)
                calls = calls + 1
                if calls == 2 then
                    return false, "slot full"
                end
                return saved_equip(uid, name)
            end

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.same({ "D67ItemA" }, State.units[a].attachments, "rollback must restore a's original set")
            assert.are.same({ "D67ItemB" }, State.units[b].attachments, "rollback must restore b's original set")
            local ledger = State.deploy_state.swapped and State.deploy_state.swapped.player1 or {}
            assert.is_nil(
                ledger[Phases._swap_ledger_key(State.units[a], 1)],
                "a swap that did not happen must not consume the once-per-phase right"
            )
        end)

        it("drives source -> target -> executed through the decision chain", function()
            local a, b = seed_pair()
            State.players.player1.hand = {}

            Phases._prompt_deploy_swap_source("player1")
            assert.are.equal("deploy_swap_source", State.pending_decision and State.pending_decision.type)

            State.resolve_decision({ target_id = a })
            assert.are.equal("deploy_swap_target", State.pending_decision and State.pending_decision.type)
            assert.is_true(id_set(State.pending_decision.context.valid_targets)[b])

            State.resolve_decision({ target_id = b })

            assert.are.same({ "D67ItemB" }, State.units[a].attachments)
            assert.are.same({ "D67ItemA" }, State.units[b].attachments)
        end)

        -- 🔴 LIVE FAILURE, in-TTS suite 2026-08-08 (s25ui.deploy_swap_exchange:
        -- expected 'deploy_equip_select', actual 'deploy_select'). A successful
        -- swap ledgers BOTH sides, so the generic auto-skip at the head of
        -- _prompt_deploy_equip -- written for a player ARRIVING at the sub-phase
        -- with nothing to do -- now sees an empty hand and no remaining swap and
        -- ends the turn on the spot. The swapping player's seat hands off in the
        -- same frame as their click.
        --
        -- ⚠️ This used to add "and that is worse here than anywhere else in
        -- the sub-phase, because the swap is the ONE deploy action whose
        -- physical half the engine does not perform -- the player drags the two
        -- attachment cards across by hand". S27 B4 moves both BOUND cards, so
        -- that half of the argument is gone for the ordinary loadout and the
        -- spec below no longer measures it. (It is not gone entirely: the move
        -- loop skips an attachment with no bound card, and pre-S27 saves,
        -- Everkeep's relic exchange and the spell re-equips all still produce
        -- those -- see the phases.lua comment for the full list.) What this
        -- spec measures is the half the live failure actually was: a
        -- click that COMPLETES an action must not also end the turn the action
        -- was taken in. The player may still want to equip from hand, and is
        -- entitled to look at the board and see the swap happened.
        it("returns control to the swapping player even when the swap was their last legal action", function()
            local a, b = seed_pair()
            State.players.player1.hand = {}

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "precondition: the swap ledgered both sides, so nothing is left and the auto-skip is armed -- "
                    .. "if this ever reads non-zero the spec below stops measuring anything"
            )
            assert.are.equal(
                "deploy_equip_select",
                State.pending_decision and State.pending_decision.type,
                "the swap ended player1's deploy turn for them -- control must come back so they can see what "
                    .. "happened, equip from hand if they still want to, and close the turn themselves"
            )
            assert.are.equal(
                "player1",
                State.pending_decision.player_key,
                "and to the player who swapped, not the opponent the hand-off would have promoted"
            )
            assert.is_false(
                State.deploy_state.done.player1,
                "nothing may mark the swapping player done before they click Done Equipping"
            )
        end)

        -- The asymmetry is deliberate, so it gets a spec of its own: the EQUIP
        -- path keeps the auto-skip. The reason is no longer "one path moves the
        -- physical cards and the other does not" -- since S27 B4 both do. It is
        -- that this is the COMMON path (an extra "Done Equipping" click on every
        -- deploy turn is a real cost), that a hand emptied by an equip is a hand
        -- the player can see is empty, and that s25ui.deploy_equip_engaged
        -- depends on the hand-off.
        it("but the equip path still hands the turn off when it empties the hand", function()
            local lonely = seed("d67_lonely", "player1", {})
            State.players.player1.hand = { "D67ItemA" }
            State.players.player1.echo = 5

            Phases._deploy_equip_execute("player1", "D67ItemA", lonely, nil)

            assert.are.same({ "D67ItemA" }, State.units[lonely].attachments, "precondition: the equip landed")
            assert.are.equal(
                "deploy_select",
                State.pending_decision and State.pending_decision.type,
                "an equip that empties the hand leaves nothing to do -- the auto-skip stays, and "
                    .. "s25ui.deploy_equip_engaged depends on it"
            )
            assert.is_true(State.deploy_state.done.player1)
        end)

        it("cancelling the source picker returns to the equip prompt with no residue", function()
            seed_pair()
            State.players.player1.hand = {}

            Phases._prompt_deploy_swap_source("player1")
            State.resolve_decision({ cancel = true })

            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue, "no residue: decision queue")
            assert.is_false(State._draining_decision_queue, "no residue: drain latch")
        end)

        it("cancelling the target picker returns to the source picker", function()
            seed_pair()
            State.players.player1.hand = {}

            Phases._prompt_deploy_swap_source("player1")
            State.resolve_decision({ target_id = "d67_a" })
            State.resolve_decision({ cancel = true })

            assert.are.equal("deploy_swap_source", State.pending_decision and State.pending_decision.type)
        end)

        -- =================================================
        -- The STALE Swap button (live report, 2026-08-09)
        --
        -- context.can_swap is captured when the panel is PAINTED, and the board
        -- keeps moving underneath it. In the live report two allies ended up
        -- 2.2" apart at the centres with 0.591" of base each side -- 1.018" of
        -- rim, eighteen thousandths outside the 1" rule -- so the Swap button
        -- still on screen had become a button for an illegal action. The click
        -- routed to _prompt_deploy_swap_source, which found no source and
        -- re-painted the SAME panel with can_swap now false. From the seat that
        -- is indistinguishable from a dead button, and it cost a round trip.
        --
        -- The engine was RIGHT to refuse. Only the silence was wrong, so these
        -- specs assert the SENTENCE, never the legality.
        -- =================================================

        ---Capture what the engine printed to chat while `fn` ran.
        ---
        ---before_each installs a silent printToAll and after_each restores the
        ---real one, so this only has to swap the sink for the duration.
        ---@param fn function
        ---@return string[]
        local function capture_prints(fn)
            local printed = {}
            _G.printToAll = function(msg)
                table.insert(printed, tostring(msg))
            end
            fn()
            _G.printToAll = function() end
            return printed
        end

        ---The one line the refusal printed. Fails loudly rather than returning
        ---"" so a spec asserting on the text cannot pass by matching nothing.
        ---@param printed string[]
        ---@return string
        local function only_line(printed)
            assert.is_true(
                #printed > 0,
                "a refused swap that says nothing is indistinguishable from a dead button -- that IS the bug"
            )
            return printed[1]
        end

        it("explains itself when a stale Swap click finds no legal source", function()
            local a, b = seed_pair()
            -- A card in hand, exactly as in the live report: the re-prompt must
            -- be the panel coming back, not the auto-skip ending the turn.
            State.players.player1.hand = { "D67ItemC" }
            State.players.player1.echo = 5

            Phases._prompt_deploy_equip("player1")
            assert.is_true(
                State.pending_decision.context.can_swap,
                "precondition: the panel paints the Swap button, which is the only reason the player clicks it"
            )

            -- The board moves under the painted panel; b walks out of the 1".
            State.units[b].position = { 2.5, 1, 0 }
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "precondition: the swap the button offers is now illegal -- the engine is right to refuse it"
            )

            local printed = capture_prints(function()
                State.resolve_decision({ swap = true })
            end)

            only_line(printed)
            assert.are.equal(
                "deploy_equip_select",
                State.pending_decision and State.pending_decision.type,
                "and the flow still comes back to the panel"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.is_false(
                State.pending_decision.context.can_swap,
                "with the button gone -- a repaint that keeps offering it is the same trap again"
            )
            assert.are.equal(0, #State._decision_queue, "no residue: decision queue")
            assert.is_false(State._draining_decision_queue, "no residue: drain latch")
            assert.is_false(State.deploy_state.done.player1, "a refused swap may not end the player's deploy turn")
            assert.are.same({ "D67ItemA" }, State.units[a].attachments, "and may not move anything")
        end)

        -- The next three pin the DIAGNOSIS, not merely the existence of a line.
        -- "Out of range", "already swapped this phase" and "Clumsy" are three
        -- different player mistakes with three different fixes: one walks a
        -- standee an inch, one cannot be fixed at all this phase, one is never
        -- fixable. A single catch-all sentence makes the player re-check all
        -- three, so each of these asserts a phrase the catch-all does NOT
        -- contain, and denies the other two conditions by name.

        it("names the RANGE failure when the allies simply stand too far apart", function()
            seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            seed("d67_b", "player1", { position = { 2.5, 1, 0 }, attachments = { "D67ItemB" } })
            State.players.player1.hand = { "D67ItemC" }

            local line = only_line(capture_prints(function()
                Phases._prompt_deploy_swap_source("player1")
            end))

            assert.is_truthy(
                line:lower():find("no ally", 1, true),
                'the failure is distance -- say so: "' .. line .. '"'
            )
            assert.is_nil(
                line:lower():find("already", 1, true),
                "nothing has been swapped yet, so blaming the once-per-phase ledger sends the player looking "
                    .. "for a rule that did not fire"
            )
            assert.is_nil(line:find("Clumsy", 1, true), "and no unit here is Clumsy")
        end)

        it("names the once-per-phase ledger when every attachment is already spent", function()
            local a, b = seed_pair()
            State.players.player1.hand = { "D67ItemC" }
            -- Both sides spent: exactly the state a completed swap leaves, which
            -- is when the panel deliberately stays up (opts.after_action) and a
            -- second Swap click is most likely.
            State.deploy_state.swapped.player1 = { ["name:D67ItemA"] = true, ["name:D67ItemB"] = true }
            assert.are.equal(0, #Phases._get_swap_sources("player1"), "precondition: nothing is still swappable")

            local line = only_line(capture_prints(function()
                Phases._prompt_deploy_swap_source("player1")
            end))

            assert.is_truthy(
                line:lower():find("already", 1, true),
                'the units are in range and unengaged -- the ledger is the whole story: "' .. line .. '"'
            )
            assert.is_nil(
                line:lower():find("no ally", 1, true),
                'these two stand 0.5" apart -- telling the player to close the distance is a WRONG instruction'
            )
            assert.is_truthy(State.units[a].attachments[1] and State.units[b].attachments[1])
        end)

        it("names Clumsy when the only unit carrying anything cannot swap at all", function()
            seed("d67_clumsy", "player1", {
                position = { 0, 1, 0 },
                attachments = { "D67ItemA" },
                skills = { { name = "Clumsy", level = 1 } },
            })
            -- In range, unengaged, willing -- and holding nothing, so it is not
            -- a carrier itself and cannot muddy the diagnosis.
            seed("d67_b", "player1", { position = { 0.5, 1, 0 } })
            State.players.player1.hand = { "D67ItemC" }
            assert.are.equal(0, #Phases._get_swap_sources("player1"), "precondition: Clumsy refuses the swap")

            local line = only_line(capture_prints(function()
                Phases._prompt_deploy_swap_source("player1")
            end))

            assert.is_truthy(
                line:find("Clumsy", 1, true),
                'name the skill: no amount of walking or waiting fixes this one -- "' .. line .. '"'
            )
            assert.is_nil(
                line:lower():find("no ally", 1, true),
                'an ally stands 0.5" away, so "no ally in range" would be a lie'
            )
        end)

        -- Mixed reasons must NOT be reported as one of them. Naming a condition
        -- that is only half the story is worse than the catch-all: the player
        -- fixes the named half and clicks again into the same silence.
        it("falls back to the general sentence when the carriers fail for different reasons", function()
            seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local clumsy = seed("d67_clumsy", "player1", {
                position = { 0.5, 1, 0 },
                attachments = { "D67ItemB" },
                skills = { { name = "Clumsy", level = 1 } },
            })
            State.players.player1.hand = { "D67ItemC" }
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "precondition: a's only neighbour is Clumsy, and Clumsy is the only thing near a"
            )

            local line = only_line(capture_prints(function()
                Phases._prompt_deploy_swap_source("player1")
            end))

            assert.is_nil(
                line:lower():find("no ally", 1, true),
                'an ally IS within 1" of the carrier -- it just cannot take the handover'
            )
            -- Assert what the sentence IS, not only what it is not. "Contains no
            -- 'no ally'" is true of EVERY string, so on its own this spec passed
            -- for any constant -- it measured nothing.
            assert.is_truthy(
                line:find('needs two unengaged allies within 1" and something still swappable this phase.', 1, true),
                "mixed reasons land on the catch-all VERBATIM, because naming either half sends the player "
                    .. 'to fix a condition that is only half the story: "'
                    .. line
                    .. '"'
            )
            assert.is_truthy(State.units[clumsy], "sanity: the Clumsy neighbour is still on the board")
        end)

        -- The two arms the three diagnosis specs above never reach. Mutating
        -- Phases._swap_refusal_reason to a constant failed only range / ledger /
        -- Clumsy, so "engaged" and "carrying nothing" were prose with no test
        -- behind them -- and "engaged" is the one the blocker below prints.
        it("names the empty-handed case when not one of your units is carrying anything", function()
            seed("d67_a", "player1", { position = { 0, 1, 0 } })
            seed("d67_b", "player1", { position = { 0.5, 1, 0 } })
            State.players.player1.hand = { "D67ItemC" }
            assert.are.equal(0, #Phases._get_swap_sources("player1"), "precondition: there is nothing to hand over")

            local line = only_line(capture_prints(function()
                Phases._prompt_deploy_swap_source("player1")
            end))

            assert.is_truthy(
                line:find("none of your units is carrying an attachment", 1, true),
                'two unengaged allies stand 0.5" apart with nothing to exchange -- the shortage is the '
                    .. 'attachment, not the geometry: "'
                    .. line
                    .. '"'
            )
            assert.is_nil(
                line:lower():find("already", 1, true),
                "nothing has been swapped this phase, so blaming the once-per-phase ledger names a rule "
                    .. "that never fired"
            )
            assert.is_nil(line:lower():find("no ally", 1, true), 'the two allies stand 0.5" apart')
        end)

        -- =================================================
        -- The board keeps moving AFTER the panel is painted
        --
        -- Engagement.is_engaged reads Engagement._engaged_pairs, a CACHE that
        -- only Engagement.update() rebuilds. Phases._prompt_deploy_equip
        -- refreshes it when it PAINTS the panel; _prompt_deploy_swap_source did
        -- not refresh it when the button was CLICKED. So the refusal AND the
        -- sentence explaining it were both computed against the board as it
        -- stood at paint time -- and then _prompt_deploy_equip one line later
        -- refreshed the cache and recomputed can_swap off the FRESH board. One
        -- click therefore said "impossible, everyone is engaged" and handed back
        -- a panel with the Swap button still on it; clicking that same button
        -- with nothing changed opened the picker and the swap worked.
        --
        -- Both directions are pinned, because the single missing refresh causes
        -- two different faults. Stale-says-engaged prints a FALSEHOOD and
        -- contradicts itself. Stale-says-free is a LEGALITY hole: it lets a unit
        -- that has since become engaged swap, which game_rules.md:139 forbids.
        -- =================================================

        it("re-reads engagement on the click, so a stale cache cannot invent an engagement excuse", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 } })
            local foe = seed("d67_foe", "player2", { position = { -0.9, 1, 0 } })
            State.players.player1.hand = { "D67ItemC" }

            -- Paint time: the carrier is pinned, so the refusal is real and the
            -- engagement sentence is the true one.
            Engagement.update()
            assert.is_true(Engagement.is_engaged(a), "precondition: the carrier is engaged when the panel is painted")
            assert.is_false(Engagement.is_engaged(b), "precondition: the enemy pins the carrier only")
            assert.are.equal(0, #Phases._get_swap_sources("player1"), "precondition: the painted board offers no swap")

            -- The board moves under the painted panel. That is the premise this
            -- whole section exists for, and nothing rebuilds the cache on a drag.
            State.units[foe].position = { 30, 1, 0 }
            assert.is_true(
                Engagement.is_engaged(a),
                "precondition: the CACHE still has the enemy adjacent -- this is the stale read under test"
            )

            local printed = capture_prints(function()
                Phases._prompt_deploy_swap_source("player1")
            end)

            assert.are.equal(
                "deploy_swap_source",
                State.pending_decision and State.pending_decision.type,
                "the enemy is 30 inches away, so the fresh board HAS a legal swap and the picker must open on "
                    .. "the FIRST click -- refusing and then re-painting the same Swap button is the "
                    .. "self-contradiction the player reported"
            )
            for _, line in ipairs(printed) do
                assert.is_nil(
                    line:find("No attachment swap available", 1, true),
                    "refusing here -- and blaming engagement for it -- is a falsehood about a board the player "
                        .. 'is looking at: "'
                        .. line
                        .. '"'
                )
            end
        end)

        it("re-reads engagement on the click, so a stale cache cannot pass an ILLEGAL swap", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            seed("d67_b", "player1", { position = { 0.5, 1, 0 } })
            State.players.player1.hand = { "D67ItemC" }

            Engagement.update()
            assert.are.equal(
                1,
                #Phases._get_swap_sources("player1"),
                "precondition: the panel really did paint a Swap button, which is why it gets clicked"
            )

            -- An enemy walks into contact after the paint. The cache has never
            -- seen it, so the mirror of the blocker: stale says "free".
            seed("d67_foe", "player2", { position = { -0.5, 1, 0 } })
            assert.is_false(Engagement.is_engaged(a), "precondition: the stale cache knows nothing about the newcomer")

            local printed = capture_prints(function()
                Phases._prompt_deploy_swap_source("player1")
            end)

            assert.are.equal(
                "deploy_equip_select",
                State.pending_decision and State.pending_decision.type,
                "an engaged unit cannot swap (game_rules.md:139) -- opening the picker here would execute an "
                    .. "ILLEGAL swap off a cache nobody refreshed"
            )
            local line = only_line(printed)
            assert.is_truthy(
                line:find("engaged", 1, true),
                'the carrier is pinned NOW, whatever the cache remembers: "' .. line .. '"'
            )
        end)

        -- =================================================
        -- EVERY exit from the swap flow, not just the successful one
        --
        -- _prompt_deploy_equip auto-skips to _deploy_player_done when the
        -- player has neither an attachment in hand nor a swap left. The SUCCESS
        -- tail of _deploy_swap_execute suppresses that with
        -- `{ after_action = true }`; every refusal and cancel in the flow
        -- re-prompted WITHOUT it. The comment there argued the refusals were
        -- safe "by construction" -- they leave the ledger untouched, so
        -- _get_swap_sources is still non-empty. That is false for the case D7
        -- exists for: the refusals fire precisely when the sources have gone
        -- away, which is the same condition the auto-skip fires on.
        --
        -- With a card in hand nothing shows: has_attachment keeps the auto-skip
        -- shut whatever the refusal does, which is why the stale-click spec
        -- above passes today with its D67ItemC in hand. These are its twins
        -- with an EMPTY hand -- and an empty hand is not an edge case here,
        -- because "a swap needs no card in hand at all".
        --
        -- Each one asserts done.player1, not merely the prompt type: the bug is
        -- a handed-off SEAT, in the same frame as a click that refused to do
        -- anything.
        -- =================================================

        it("a refused Swap click may not end the deploy turn of a player holding nothing", function()
            local a, b = seed_pair()
            State.players.player1.hand = {}

            Phases._prompt_deploy_equip("player1")
            assert.is_true(
                State.pending_decision.context.can_swap,
                "precondition: the panel paints the Swap button, which is the only reason the player clicks it"
            )

            -- The board moves under the painted panel -- the live 2026-08-09
            -- report, where an ally drifted eighteen thousandths past the 1".
            State.units[b].position = { 2.5, 1, 0 }
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "precondition: the button now offers an illegal swap, so the engine is right to refuse it"
            )

            capture_prints(function()
                State.resolve_decision({ swap = true })
            end)

            assert.is_false(
                State.deploy_state.done.player1,
                "refusing an action is not the same event as finishing a turn -- the player never said they "
                    .. "were done, and the refusal printed one line earlier says the opposite"
            )
            assert.are.equal(
                "deploy_equip_select",
                State.pending_decision and State.pending_decision.type,
                "and the panel must come back to them, not the opponent's staging prompt"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.same({ "D67ItemA" }, State.units[a].attachments, "and nothing moved")
        end)

        it("cancelling the source picker may not end the turn once the swap has gone stale", function()
            local _, b = seed_pair()
            State.players.player1.hand = {}

            Phases._prompt_deploy_swap_source("player1")
            assert.are.equal("deploy_swap_source", State.pending_decision and State.pending_decision.type)

            -- The player drags a standee while the source buttons are up, then
            -- changes their mind. Cancel is the one answer that asks for
            -- NOTHING to happen; it is the worst one to end a turn on.
            State.units[b].position = { 2.5, 1, 0 }

            capture_prints(function()
                State.resolve_decision({ cancel = true })
            end)

            assert.is_false(State.deploy_state.done.player1, "a plain Cancel may not cost the player their turn")
            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
        end)

        it("an answer naming a unit that was never a source comes back to the panel", function()
            local _, b = seed_pair()
            State.players.player1.hand = {}

            Phases._prompt_deploy_swap_source("player1")
            State.units[b].position = { 2.5, 1, 0 }

            -- Not reachable from a seat -- the buttons are painted from the
            -- source list. Trivially reachable by the Stage 3 bot, which
            -- composes its own answers, and G1 says an answer nobody claims
            -- must never cost more than a re-prompt.
            capture_prints(function()
                State.resolve_decision({ target_id = "d67_never_existed" })
            end)

            assert.is_false(State.deploy_state.done.player1, "an unrecognised answer must not hand the seat over")
            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
        end)

        it("the executor handed a unit that is gone re-opens the panel instead of ending the turn", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            State.players.player1.hand = {}
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                'precondition: no partner within 1", so the auto-skip is armed behind the refusal'
            )

            capture_prints(function()
                Phases._deploy_swap_execute("player1", a, "d67_never_existed")
            end)

            assert.is_false(State.deploy_state.done.player1)
            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
        end)

        it("the executor's cap refusal re-opens the panel instead of ending the turn", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local b = seed("d67_b", "player1", {
                position = { 0.5, 1, 0 },
                attachments = { "D67ItemB", "D67ItemC" },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            -- S234 (changed deliberately): b full with both items spent is
            -- the cap-only refusal now (a one-for-one trade would be legal).
            State.deploy_state.swapped.player1["name:D67ItemB"] = true
            State.deploy_state.swapped.player1["name:D67ItemC"] = true
            State.players.player1.hand = {}
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "precondition: b has no room and nothing free to give back, so no pair is legal and the "
                    .. "auto-skip is armed"
            )

            capture_prints(function()
                Phases._deploy_swap_execute("player1", a, b)
            end)

            assert.is_false(
                State.deploy_state.done.player1,
                "the guards upstream make this unreachable through the pickers TODAY -- leaving it the one "
                    .. "exit that still ends the turn is how the first one got missed"
            )
            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
        end)

        -- =================================================
        -- The three exits of _deploy_swap_execute nothing was measuring
        --
        -- The block above pins five exits. Three more carry the same flag and
        -- were pinned by NOTHING: reverting `{ after_action = true }` on the
        -- registry bail-out, on the engagement refusal or on the rollback tail
        -- left the suite at 3971 successes / 0 failures. Measured, one exit at
        -- a time, before these three were written.
        --
        -- They are not untested branches -- two of them have exercisers, and
        -- the registry bail-out has none at all (an `error()` planted on it was
        -- reached by zero specs). The two that ARE exercised leave a card in
        -- HAND, and `has_attachment` alone keeps the auto-skip shut whatever
        -- the flag does. So the exercisers pass identically with the flag and
        -- without it: they prove the refusal is correct and say nothing about
        -- the turn surviving it.
        --
        -- Each twin below therefore does three things the exerciser does not:
        -- empties the hand, asserts `#_get_swap_sources == 0` as a PRECONDITION
        -- (the auto-skip is armed at the moment the exit re-prompts -- without
        -- that the twin measures nothing either), and asserts
        -- `done.player1 == false` rather than merely the prompt type. The bug
        -- is a handed-off SEAT; `deploy_select` for player2 is what it looks
        -- like from outside, but `done` is what it IS.
        --
        -- 🔴 Two of the three are entered with a pair the executor can no
        -- longer justify, and that is reachable from a seat, not a contrivance:
        -- _prompt_deploy_swap_target validates the answer against the partner
        -- list captured when the buttons were PAINTED, and _deploy_swap_execute
        -- re-checks engagement, eligibility and caps -- but never RANGE. So a
        -- partner dragged out of the 1" while its own Target button is on
        -- screen still commits. That is the live 2026-08-09 drift (2.2" at the
        -- centres, 1.018" of rim) arriving one click further down the flow.
        -- =================================================

        it("the executor bailing out on a missing registry re-opens the panel instead of ending the turn", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local b = seed("d67_b", "player1", { position = { 2.5, 1, 0 }, attachments = { "D67ItemB" } })
            State.players.player1.hand = {}
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                'precondition: the partner drifted past the 1" while its Target button was up, so the auto-skip '
                    .. "is armed behind the bail-out"
            )

            -- The one exit here that is NOT about the board: a module-load
            -- guard. It cannot fire in a built save (the modules concatenate
            -- into one chunk), which is exactly why nothing was measuring it --
            -- and why it is the last place anyone would look for a lost turn.
            -- Whatever it fires for, it is a bail-out: the engine declining to
            -- act is never the player saying they are done.
            local saved_unequip = EffectRegistry.unequip_attachment
            EffectRegistry.unequip_attachment = nil
            Phases._deploy_swap_execute("player1", a, b)
            EffectRegistry.unequip_attachment = saved_unequip

            assert.is_false(
                State.deploy_state.done.player1,
                "an engine that declined to run the swap at all may not charge the player a turn for it"
            )
            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.same({ "D67ItemA" }, State.units[a].attachments, "and nothing moved")
            assert.are.same({ "D67ItemB" }, State.units[b].attachments)
        end)

        it("the executor's engagement refusal re-opens the panel instead of ending the turn", function()
            local a, b = seed_pair()
            State.players.player1.hand = {}

            -- An enemy walks into contact while the partner buttons are up. The
            -- pair handed to the executor came off the list painted before it
            -- arrived, so the commit is the last place this swap can be
            -- refused -- and refusing is the whole point of the refresh there.
            seed("d67_foe", "player2", { position = { -0.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(a), "precondition: the carrier is pinned NOW")
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "precondition: game_rules.md:139 leaves this player no swap at all, so the auto-skip is armed "
                    .. "behind the refusal"
            )

            capture_prints(function()
                Phases._deploy_swap_execute("player1", a, b)
            end)

            assert.is_false(
                State.deploy_state.done.player1,
                "the existing exerciser for this refusal holds D67ItemC in hand, which keeps the auto-skip shut "
                    .. "for a reason that has nothing to do with the flag -- with an empty hand a correct "
                    .. "refusal ends the turn instead"
            )
            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.same({ "D67ItemA" }, State.units[a].attachments, "and the refused swap moved nothing")
            assert.are.same({ "D67ItemB" }, State.units[b].attachments)
        end)

        it("the executor's rollback re-opens the panel instead of ending the turn", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local b = seed("d67_b", "player1", { position = { 2.5, 1, 0 }, attachments = { "D67ItemB" } })
            State.players.player1.hand = {}
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                'precondition: the partner drifted past the 1" while its Target button was up, so the auto-skip '
                    .. "is armed behind the rollback"
            )

            -- The failing equip has to be injected (S27 C6 says the same of the
            -- rollback specs above): every production refusal EffectRegistry
            -- can raise here -- Clumsy, a full item slot, a full relic slot --
            -- was already excluded by _swap_caps_ok and the picker filters.
            -- What is NOT injected is the state the rollback leaves: both units
            -- back on their original loadout, which is precisely the "the
            -- refusals are safe by construction, the ledger is untouched"
            -- argument -- and the ledger was never the only way to run out of
            -- sources.
            local calls = 0
            EffectRegistry.equip_attachment = function(uid, name, guid)
                calls = calls + 1
                if calls == 1 then
                    return false, "slot full"
                end
                return saved_equip(uid, name, guid)
            end

            capture_prints(function()
                Phases._deploy_swap_execute("player1", a, b)
            end)

            assert.are.same({ "D67ItemA" }, State.units[a].attachments, "precondition: the rollback restored a")
            assert.are.same({ "D67ItemB" }, State.units[b].attachments, "precondition: the rollback restored b")
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "and a complete rollback puts the board back exactly as it was -- still with no swap on offer"
            )
            assert.is_false(
                State.deploy_state.done.player1,
                "a swap that DID NOT HAPPEN, announced to the player as 'attachments restored', must not also "
                    .. "cost them the turn they were going to retry it in"
            )
            assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
        end)

        -- =================================================
        -- The cache is stale at step 2 and step 3 as well
        --
        -- _prompt_deploy_swap_source refreshes Engagement on the click, which
        -- closes the paint -> click window. It does not close click -> click:
        -- the source picker and then the partner picker are two more moments
        -- the player spends looking at buttons while standees move, and both
        -- of the steps below re-derived legality off the cache as it stood at
        -- the previous click. Stale-says-free is the legality direction --
        -- game_rules.md:139 forbids an engaged unit from swapping at all.
        -- =================================================

        it("re-reads engagement when the SOURCE is picked, so a unit pinned since cannot open a swap", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            seed("d67_b", "player1", { position = { 0.5, 1, 0 }, attachments = { "D67ItemB" } })
            State.players.player1.hand = { "D67ItemC" }

            Phases._prompt_deploy_swap_source("player1")
            assert.are.equal(
                "deploy_swap_source",
                State.pending_decision and State.pending_decision.type,
                "precondition: the picker really did open, which is why a source gets clicked"
            )

            -- The enemy arrives while the SOURCE buttons are on screen. Step
            -- 1's refresh is already behind us and nothing rebuilds the cache
            -- on a drag.
            seed("d67_foe", "player2", { position = { -0.5, 1, 0 } })
            assert.is_false(Engagement.is_engaged(a), "precondition: the cache has never seen the newcomer")

            capture_prints(function()
                State.resolve_decision({ target_id = a })
            end)

            assert.are_not.equal(
                "deploy_swap_target",
                State.pending_decision and State.pending_decision.type,
                "the carrier is pinned NOW -- painting partner buttons for it offers a swap game_rules.md:139 "
                    .. "forbids, off a cache nobody refreshed since the previous click"
            )
            assert.is_not_nil(State.pending_decision, "and refusing may not leave the phase with no prompt up")
        end)

        it("re-reads engagement on the COMMIT, so a unit pinned since the partner list cannot swap", function()
            local a, b = seed_pair()
            State.players.player1.hand = { "D67ItemC" }
            Engagement.update()

            -- The last window: the partner buttons are up, and the player
            -- studies them while an enemy walks in.
            seed("d67_foe", "player2", { position = { -0.5, 1, 0 } })
            assert.is_false(Engagement.is_engaged(a), "precondition: the stale cache knows nothing about the newcomer")

            capture_prints(function()
                Phases._deploy_swap_execute("player1", a, b)
            end)

            assert.are.same(
                { "D67ItemA" },
                State.units[a].attachments,
                "the executor validates the pair against a list captured when the prompt went up, so this is "
                    .. "the last place an illegal swap can still be refused -- and it had no engagement test "
                    .. "of its own at all"
            )
            assert.are.same({ "D67ItemB" }, State.units[b].attachments)
            local ledger = State.deploy_state.swapped and State.deploy_state.swapped.player1 or {}
            assert.is_nil(
                ledger[Phases._swap_ledger_key(State.units[a], 1)],
                "a refused swap must not consume the once-per-phase right"
            )
        end)

        -- The fifth arm of _swap_refusal_reason. Two allies unengaged, willing
        -- and half an inch apart still cannot swap when the exchange would
        -- overrun a slot cap -- and the catch-all sentence tells that player to
        -- find "two unengaged allies within 1"", which is exactly what they are
        -- looking at. Naming the cap is the difference between a rule they can
        -- read and a board they will re-measure for nothing.
        it("names the attachment cap when the limit is the only thing in the way", function()
            seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            seed("d67_b", "player1", {
                position = { 0.5, 1, 0 },
                attachments = { "D67ItemB", "D67ItemC" },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            -- S234 (changed deliberately): at attachment granularity a
            -- same-kind exchange keeps both counts, so the cap can only be in
            -- the way when b is full and its items are spent.
            State.deploy_state.swapped.player1["name:D67ItemB"] = true
            State.deploy_state.swapped.player1["name:D67ItemC"] = true
            State.players.player1.hand = { "D67ItemC" }
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "precondition: b has no room for a's item and nothing free to give back"
            )

            local line = only_line(capture_prints(function()
                Phases._prompt_deploy_swap_source("player1")
            end))

            assert.is_truthy(
                line:find("attachment limit", 1, true),
                'the units are in range, unengaged and unspent: the cap is the whole story: "' .. line .. '"'
            )
            assert.is_nil(
                line:lower():find("no ally", 1, true),
                'these two stand 0.5" apart -- telling the player to close the distance is a WRONG instruction'
            )
            assert.is_nil(line:lower():find("already", 1, true), "nothing has been swapped this phase")
        end)
    end)

    -- =====================================================
    -- S27 B4 -- binding the physical card through the deploy flow
    --
    -- The live complaint this whole stage exists for: "I can't verify if items
    -- swapped ... I don't see what items these two units have on them". An
    -- attachment was a bare string in `unit.attachments`, so the swap moved
    -- NEITHER card and the board never showed the exchange.
    --
    -- Every binding here is read back through the PUBLIC accessor
    -- (EffectRegistry.attachment_guid), never off `unit.attachment_guids`
    -- directly: the accessor is what maps registry's "" sentinel to nil, and a
    -- spec that pokes the raw field would pass on a list that has silently gone
    -- sparse -- which is the exact failure mode B1 measured in the live VM
    -- (a hole makes JSON.encode emit `null` and the decoded list truncates at
    -- it, with no error anywhere).
    -- =====================================================

    describe("S27 B4 attachment card binding", function()
        ---As much of a physical TTS card as the deploy flow ever touches.
        ---@param guid string
        ---@return table
        local function fake_card(guid)
            return {
                getGUID = function()
                    return guid
                end,
            }
        end

        ---Record every (unit_id, card_guid, slot_index) the engine asks the
        ---Bridge to dock. Returns the live list, so a spec reads it after the
        ---act.
        ---
        ---🔴 The slot index is recorded because without it this recorder cannot
        ---SEE S27 C1: two cards docked at the same position are two entries
        ---here either way. `index` is absent (not nil-valued) on the equip path,
        ---which passes no index — so the `are.same` assertions written against
        ---the two-field shape still hold there.
        ---@return table[]
        local function record_moves()
            local moves = {}
            _G.Bridge.move_card_to_attachment_slot = function(uid, guid, slot_index)
                table.insert(moves, { unit_id = uid, guid = guid, index = slot_index })
            end
            return moves
        end

        ---@param uid string
        ---@param index number
        ---@return string|nil
        local function bound(uid, index)
            if not (EffectRegistry and EffectRegistry.attachment_guid) then
                return nil
            end
            return EffectRegistry.attachment_guid(State.units[uid], index)
        end

        ---Two allies 0.5" apart, each holding one BOUND item.
        ---@return string a, string b
        local function seed_bound_pair()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 } })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 } })
            local ok_a = saved_equip(a, "D67ItemA", "cardA")
            local ok_b = saved_equip(b, "D67ItemB", "cardB")
            assert.is_true(ok_a, "precondition: A is holding a bound item")
            assert.is_true(ok_b, "precondition: B is holding a bound item")
            return a, b
        end

        -- -------------------------------------------------
        -- The equip path
        -- -------------------------------------------------

        it("the deploy equip binds the dropped card to the attachment it creates", function()
            local target = seed("d67_t", "player1", {})
            State.players.player1.hand = { "D67ItemA" }
            State.players.player1.echo = 5

            Phases._deploy_equip_execute("player1", "D67ItemA", target, fake_card("equipguid"))

            assert.are.same({ "D67ItemA" }, State.units[target].attachments, "precondition: the equip landed")
            assert.are.equal(
                "equipguid",
                bound(target, 1),
                "_deploy_equip_execute already read this GUID to hand to the Bridge and then threw it away twelve "
                    .. "lines later -- it must reach EffectRegistry.equip_attachment's third argument, or nothing "
                    .. "downstream (defeat discard, swap, relic stamp) can ever find the card again"
            )
        end)

        it("and still docks that card next to the standee", function()
            local target = seed("d67_t", "player1", {})
            State.players.player1.hand = { "D67ItemA" }
            State.players.player1.echo = 5
            local moves = record_moves()

            Phases._deploy_equip_execute("player1", "D67ItemA", target, fake_card("equipguid"))

            assert.are.equal(1, #moves, "the physical move is pre-existing behaviour and must survive the rewire")
            assert.are.same({ unit_id = target, guid = "equipguid" }, moves[1])
        end)

        it("a GUID-less drop still equips, and leaves the attachment unbound", function()
            local target = seed("d67_t", "player1", {})
            State.players.player1.hand = { "D67ItemA" }
            State.players.player1.echo = 5
            local moves = record_moves()

            Phases._deploy_equip_execute("player1", "D67ItemA", target, nil)

            assert.are.same({ "D67ItemA" }, State.units[target].attachments)
            assert.is_nil(
                bound(target, 1),
                "there is no object to record -- inventing one would send a real card somewhere later"
            )
            assert.are.equal(0, #moves, "and nothing to move")
        end)

        -- -------------------------------------------------
        -- The swap path -- the user-visible point of the stage
        -- -------------------------------------------------

        it("the swap physically moves BOTH cards", function()
            local a, b = seed_bound_pair()
            local moves = record_moves()

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.same({ "D67ItemB" }, State.units[a].attachments, "precondition: the logical swap happened")
            assert.are.same({ "D67ItemA" }, State.units[b].attachments)
            assert.are.equal(2, #moves, "one card each way -- the live complaint was that NEITHER card moved")
            local dest = {}
            for _, m in ipairs(moves) do
                dest[m.guid] = m.unit_id
            end
            assert.are.equal(a, dest["cardB"], "B's card docks on A, which is where B's item now is")
            assert.are.equal(b, dest["cardA"], "and A's card docks on B")
        end)

        -- 🔴 S27 C1 -- the blocker. Bridge.move_card_to_attachment_slot derives
        -- its dock from `#unit.attachments` AT CALL TIME, and this executor runs
        -- BOTH equips and only THEN dispatches the moves. A unit receiving two
        -- attachments therefore reads `count == 2` on both calls: both cards go
        -- to the same x/y/z with the same rotation, and the first dock stays
        -- empty. Reachable with no special skills at all -- _slot_caps gives
        -- every unit 1 item + 1 relic and _swap_eligible hands over ALL eligible
        -- attachments, so relic + item vs an empty ally transfers both.
        --
        -- The recorded index is what the executor knows and the Bridge cannot:
        -- the position each name landed at inside `unit.attachments`.
        it("a swap that hands TWO attachments to one unit docks them in DIFFERENT slots", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 } })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 } })
            assert.is_true(saved_equip(a, "D67Relic", "cardRelic"), "precondition: A holds a bound relic")
            assert.is_true(saved_equip(a, "D67ItemA", "cardItem"), "precondition: and a bound item, in the same list")
            assert.are.equal(0, #State.units[b].attachments, "precondition: B is empty, so it can take both")
            local moves = record_moves()

            -- S234 (changed deliberately): one move carries ONE attachment, so
            -- the two cards cross in two hand-overs. The dock index is still
            -- what is measured: the second card lands at attachments[2].
            Phases._deploy_swap_execute("player1", a, b, { give = 1, give_name = "D67Relic" })
            Phases._deploy_swap_execute("player1", a, b, { give = 1, give_name = "D67ItemA" })

            assert.are.same(
                { "D67Relic", "D67ItemA" },
                State.units[b].attachments,
                "precondition: both attachments crossed -- 1 relic + 1 item is inside every unit's caps"
            )
            assert.are.equal(0, #State.units[a].attachments)
            assert.are.equal(2, #moves, "precondition: both physical cards were dispatched")

            local by_guid = {}
            for _, m in ipairs(moves) do
                by_guid[m.guid] = m
            end
            assert.are.equal(
                1,
                by_guid["cardRelic"].index,
                "the relic landed at attachments[1], so it must be told to dock at slot 1 -- the Bridge's own "
                    .. "count-derived guess reads 2 here, because BOTH equips already landed"
            )
            assert.are.equal(2, by_guid["cardItem"].index, "and the item landed at attachments[2]")
            assert.are_not.equal(
                moves[1].index,
                moves[2].index,
                "two cards sent to one position is the S27 complaint verbatim -- the player sees ONE card where "
                    .. "the unit holds two -- and two coincident UNLOCKED Cards are what TTS groups into a Deck, "
                    .. "after which getObjectFromGUID answers nil for BOTH bindings"
            )
        end)

        it("carries the bindings across with the items, so the cards stay findable", function()
            local a, b = seed_bound_pair()

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.equal("cardB", bound(a, 1), "unequip hands the GUID back; equip must take it on again")
            assert.are.equal("cardA", bound(b, 1))
        end)

        it("moves only the card it has, when one side of the swap predates the binding", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 } })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 }, attachments = { "D67ItemB" } })
            local ok_a = saved_equip(a, "D67ItemA", "cardA")
            assert.is_true(ok_a, "precondition: only A's item is bound")
            local moves = record_moves()

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.equal(1, #moves, "B's item came off a pre-S27 save -- there is no object to carry across")
            -- `index` is the landing slot the executor recorded (S27 C1): B's
            -- unbound item came OFF, so A's card lands at attachments[1].
            assert.are.same({ unit_id = b, guid = "cardA", index = 1 }, moves[1])
            assert.are.same({ "D67ItemB" }, State.units[a].attachments, "and the logical swap still completes")
            assert.are.same({ "D67ItemA" }, State.units[b].attachments)
        end)

        -- 🔴 S27 C3, and the reason the half-swap above is worth a spec of its
        -- own: REFORGE used to produce that same unbound shape, in a game that
        -- had never seen a pre-S27 save. Bridge.move_card_from_discard_to_attachment_slot
        -- was widened in Stage B to hand its docked card's GUID back, and its
        -- only caller (the Reforge callback in phases.lua) discarded it — so
        -- every Reforged item was unbound forever, and the swap's physical loop
        -- SKIPS unbound entries. Reforge in round 1's action phase, swap in
        -- round 2's deploy phase: the player watches ONE card fly across and
        -- has to drag the other by hand, which reads as a broken swap rather
        -- than a broken Reforge.
        --
        -- Driven through the real prompt callback rather than by hand-binding
        -- the item, because the defect was entirely in the wiring: every layer
        -- underneath it (the Bridge's second return, the swap's move loop) was
        -- already correct and already had passing specs.
        it("a REFORGED item is bound too, so a Reforge-then-swap still carries BOTH cards", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 } })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 } })
            local caster = seed("d67_caster", "player1", { position = { 1, 1, 0 } })
            assert.is_true(saved_equip(b, "D67ItemB", "cardB"), "precondition: B's item came off a normal equip")
            State.players.player1.discard = { "D67ItemA" }
            _G.Bridge.move_card_from_discard_to_attachment_slot = function(_pk, _item, _uid)
                return true, "reforgedCard"
            end
            -- lua/effects/skills.lua's Reforge resolver, in miniature: it takes
            -- the card out of the discard and equips it TWO-ARG (:1168). That
            -- two-arg equip is not a bug — the dock offset is derived from
            -- #unit.attachments, so the equip MUST precede the move, and the
            -- card is only identified by the move itself.
            local saved_apskills = _G.APSkills
            _G.APSkills = {
                DEFINITIONS = { Reforge = { ap_cost = 2, effect = "reforge", target_filter = "reforge", range = 6 } },
                use_skill = function(_uid, _name, targets, cb)
                    for i, c in ipairs(State.players.player1.discard) do
                        if c == targets[1] then
                            table.remove(State.players.player1.discard, i)
                            break
                        end
                    end
                    EffectRegistry.equip_attachment(targets[2], targets[1])
                    cb({ valid = true })
                end,
            }

            Phases._prompt_skill_reforge_target(caster, "Reforge", "D67ItemA")
            State.pending_decision.callback({ target_id = a, confirmed = true })
            _G.APSkills = saved_apskills

            assert.are.same({ "D67ItemA" }, State.units[a].attachments, "precondition: the Reforge equipped it")
            assert.are.equal(
                "reforgedCard",
                bound(a, 1),
                "the dock already knew which object it moved -- dropping that GUID is what left the item unbound"
            )

            local moves = record_moves()
            Phases._deploy_swap_execute("player1", a, b)

            assert.are.equal(2, #moves, "a mixed bound/Reforged pair must move BOTH cards, not one")
            local dest = {}
            for _, m in ipairs(moves) do
                dest[m.guid] = m.unit_id
            end
            assert.are.equal(b, dest["reforgedCard"], "the Reforged card docks on B, which now holds the item")
            assert.are.equal(a, dest["cardB"])
        end)

        it("a failed swap rolls both BINDINGS back, not just both names", function()
            local a, b = seed_bound_pair()
            local calls = 0
            EffectRegistry.equip_attachment = function(uid, name, guid)
                calls = calls + 1
                if calls == 2 then
                    return false, "slot full"
                end
                return saved_equip(uid, name, guid)
            end
            local moves = record_moves()

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.same({ "D67ItemA" }, State.units[a].attachments, "precondition: the names rolled back")
            assert.are.same({ "D67ItemB" }, State.units[b].attachments)
            assert.are.equal(
                "cardA",
                bound(a, 1),
                "the rollback re-equips from the name list alone unless the GUID is threaded into it too -- and a "
                    .. "re-equip that drops the GUID strands a card that is still sitting on the standee"
            )
            assert.are.equal("cardB", bound(b, 1))
            assert.are.equal(0, #moves, "and nothing may move physically: the swap did not happen")
        end)

        -- 🔴 S27 C6. The rollback asked EffectRegistry.unequip_attachment for a
        -- NAME while it was already holding the GUID -- and that primitive
        -- removes the FIRST name match. If the receiving unit kept a same-named
        -- attachment that was never part of the swap, the rollback strips the
        -- KEPT copy and leaves the INCOMING card's GUID bound to the surviving
        -- name: two units bound to one physical card, and one card bound to
        -- nothing. A later defeat walks the GUID path (which deliberately does
        -- not re-check the name) and flies a card lying under a DIFFERENT unit
        -- into the discard.
        --
        -- Honest reachability: no natural trigger. _swap_caps_ok counts slots
        -- exactly as equip_attachment does, every intermediate count is <= the
        -- pre-checked final one, and both pickers filter Clumsy -- so the
        -- refusal that starts this rollback has to be injected, as it is here.
        -- The rollback is nonetheless load-bearing for BINDINGS in a way it
        -- never was for bare names, and it does still run: this suite's own
        -- doubles reach it, and any refusal added to equip_attachment later
        -- would too.
        it("a failed swap unequips the entry it CREATED, not a same-named copy the unit kept", function()
            local a = seed("d67_a", "player1", {
                position = { 0, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 } })
            assert.is_true(saved_equip(a, "D67ItemB", "cardKept"), "precondition: A holds a D67ItemB of its own")
            assert.is_true(saved_equip(a, "D67ItemA", "cardA"), "precondition: and the item it is about to trade")
            assert.is_true(saved_equip(b, "D67ItemB", "cardB"), "precondition: B's item shares A's kept item's NAME")
            -- A's own D67ItemB is already spent this phase, so only D67ItemA is
            -- eligible to leave A -- which is exactly what lets a SECOND
            -- D67ItemB land on A and sit beside the kept one.
            State.deploy_state.swapped.player1["cardKept"] = true

            local calls = 0
            EffectRegistry.equip_attachment = function(uid, name, guid)
                calls = calls + 1
                if calls == 2 then
                    return false, "slot full"
                end
                return saved_equip(uid, name, guid)
            end

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.same(
                { "D67ItemB", "D67ItemA" },
                State.units[a].attachments,
                "precondition: the NAMES roll back correctly either way -- only the bindings can tell them apart"
            )
            assert.are.equal(
                "cardKept",
                bound(a, 1),
                "the rollback must take off the copy it added (index 2), not the first name match (index 1) -- "
                    .. "removing the kept copy leaves the INCOMING card's GUID bound to A's own item"
            )
            assert.are.equal("cardA", bound(a, 2), "and A's traded item comes home still bound to its own card")
            assert.are.equal("cardB", bound(b, 1), "B keeps its own card")

            local seen = {}
            for _, uid in ipairs({ a, b }) do
                for i = 1, #State.units[uid].attachments do
                    local g = bound(uid, i)
                    if g then
                        assert.is_nil(
                            seen[g],
                            "no physical card may be bound to two attachments at once -- on a later defeat the "
                                .. "GUID path would fly a card lying under a DIFFERENT unit into the discard"
                        )
                        seen[g] = uid
                    end
                end
            end
        end)

        -- The other half of C6: today the three rollback calls throw their
        -- return values away. A rollback re-equip that refuses does not merely
        -- fail to restore -- the attachment was already unequipped at the top of
        -- the executor, so it is DELETED from the game, silently, on a path
        -- whose whole promise is "everything is back where it was".
        it("surfaces a rollback re-equip that fails instead of deleting the attachment silently", function()
            local a, b = seed_bound_pair()
            local msgs = {}
            _G.printToAll = function(msg)
                table.insert(msgs, tostring(msg))
            end
            local calls = 0
            EffectRegistry.equip_attachment = function(uid, name, guid)
                calls = calls + 1
                -- 2 = the swap's second placement (starts the rollback),
                -- 3 = the rollback's own re-equip of A's original item.
                if calls == 2 or calls == 3 then
                    return false, "slot full"
                end
                return saved_equip(uid, name, guid)
            end

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.equal(0, #State.units[a].attachments, "precondition: the re-equip really did refuse")
            local said = table.concat(msgs, " | ")
            assert.is_not_nil(
                said:lower():find("rollback incomplete", 1, true),
                "a rollback that did not roll back has to say so -- got: " .. said
            )
            assert.is_not_nil(
                said:find("D67ItemA", 1, true),
                "and it has to name the card that is now on the table bound to nothing -- got: " .. said
            )
        end)

        -- -------------------------------------------------
        -- The ledger, re-keyed on the card rather than the name
        -- -------------------------------------------------

        it("spends the CARD that moved, keyed by its GUID", function()
            local a, b = seed_bound_pair()

            Phases._deploy_swap_execute("player1", a, b)

            local ledger = State.deploy_state.swapped and State.deploy_state.swapped.player1 or {}
            assert.is_true(ledger["cardA"], "the once-per-phase right belongs to the card, not to its name")
            assert.is_true(ledger["cardB"])
            assert.is_nil(ledger["D67ItemA"], "a bare name key is what locked every copy of a duplicated item")
            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "and it must still lock the two cards that did move"
            )
        end)

        it("so a SECOND copy of the same item is still swappable", function()
            local a, b = seed_bound_pair()
            local c = seed("d67_c", "player1", { position = { 10, 1, 0 } })
            local d = seed("d67_d", "player1", { position = { 10.5, 1, 0 } })
            local ok_c = saved_equip(c, "D67ItemA", "copy2")
            local ok_d = saved_equip(d, "D67ItemC", "cardC")
            assert.is_true(ok_c, "precondition: C holds the OTHER copy of the item A is about to swap away")
            assert.is_true(ok_d)

            Phases._deploy_swap_execute("player1", a, b)

            local sources = id_set(Phases._get_swap_sources("player1"))
            assert.is_true(
                sources[c],
                "the documented over-restriction: a name-keyed ledger locks BOTH copies the moment either one "
                    .. "moves, and C's copy never went anywhere"
            )
            assert.is_true(sources[d], "and D's partner slot goes with it -- C has nothing to give in exchange")
        end)

        it("an UNBOUND attachment still spends by name, under a key no GUID can be mistaken for", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 }, attachments = { "D67ItemB" } })

            Phases._deploy_swap_execute("player1", a, b)

            local ledger = State.deploy_state.swapped and State.deploy_state.swapped.player1 or {}
            assert.is_true(ledger["name:D67ItemA"], "a pre-S27 save has no GUIDs, so the name fallback is all it has")
            assert.is_true(ledger["name:D67ItemB"])
            assert.are.equal(0, #Phases._get_swap_sources("player1"), "and it must lock exactly as it always did")
        end)

        -- 🔴 The one case re-keying on the GUID made WORSE, and how S234 closes it.
        --
        -- Until S234 the executor could only ask EffectRegistry.unequip_attachment
        -- for a NAME (first match), so of two copies on one unit with one spent
        -- it would have moved the SPENT one; _swap_eligible therefore widened
        -- spent-ness to the whole name on the unit and locked both copies, and
        -- this spec pinned that lock ("refuses to move a duplicate whose twin on
        -- the SAME unit is already spent").
        --
        -- S234 (changed deliberately): every move names a POSITION and the
        -- executor removes it with EffectRegistry.unequip_attachment_at, so the
        -- widening is lifted. The unspent copy moves, the spent copy stays, and
        -- the card that moves is the one picked -- never its twin.
        it("moves the unspent duplicate BY POSITION while its spent twin on the same unit stays", function()
            local a = seed("d67_a", "player1", {
                position = { 0, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            local b = seed("d67_b", "player1", {
                position = { 0.5, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            local ok_a = saved_equip(a, "D67ItemA", "cardA")
            local ok_b = saved_equip(b, "D67ItemB", "cardB1")
            assert.is_true(ok_a)
            assert.is_true(ok_b)

            -- Swap 1: B's cardB1 exchanged for A's cardA.
            Phases._deploy_swap_execute("player1", b, a, { give = 1, give_name = "D67ItemB", take = 1 })
            assert.are.same({ "D67ItemB" }, State.units[a].attachments, "precondition: swap 1 carried cardB1 to A")
            assert.are.equal("cardB1", bound(a, 1), "precondition: and the ledger spent it")

            -- A SECOND, different card of the same name arrives on A.
            local ok_2 = saved_equip(a, "D67ItemB", "cardB2")
            assert.is_true(ok_2, "precondition: Man-at-Arms lets A hold two items")
            local atts = Phases._get_swap_attachments("player1", a)
            assert.are.equal(1, #atts, "only one copy is still free")
            assert.are.equal(2, atts[1].index, "and it is the second one, cardB2")
            local moves = record_moves()

            Phases._deploy_swap_execute("player1", a, b, { give = 2, give_name = "D67ItemB" })

            assert.are.same({ "D67ItemB" }, State.units[a].attachments)
            assert.are.equal("cardB1", bound(a, 1), "the spent copy may not move a second time")
            assert.are.same({ "D67ItemA", "D67ItemB" }, State.units[b].attachments)
            assert.are.equal("cardB2", bound(b, 2), "the copy that moved is the one picked, by position")
            assert.are.equal(1, #moves)
            assert.are.equal("cardB2", moves[1].guid)
        end)

        it("Phases._swap_ledger_key answers the GUID when bound and the name fallback when not", function()
            local u = seed("d67_u", "player1", {})
            local ok_i = saved_equip(u, "D67ItemA", "cardA")
            local ok_r = saved_equip(u, "D67Relic")
            assert.is_true(ok_i, "precondition: one bound item")
            assert.is_true(ok_r, "precondition: one unbound relic in the same list")

            assert.are.equal("cardA", Phases._swap_ledger_key(State.units[u], 1))
            assert.are.equal(
                "name:D67Relic",
                Phases._swap_ledger_key(u, 2),
                "a unit_id must work too -- lua/test_harness.lua reads the ledger and cannot see phases.lua locals"
            )
            assert.is_nil(Phases._swap_ledger_key(u, 3), "no attachment at that index, so no key")
        end)

        -- -------------------------------------------------
        -- S27 C5 -- a ledger written by a PRE-S27 build
        -- -------------------------------------------------
        --
        -- 🔴 State.deploy_state.swapped is a bare deep_copy in State.serialize
        -- with no migration anywhere, and it survives a save/load taken mid
        -- deploy phase -- which is a perfectly ordinary thing to do, since the
        -- sub-phase is a sequence of decisions and the ledger is only nilled
        -- when BOTH players finish. A game saved by the build before this one
        -- reloads with `swapped.player1["Great Shield"] = true`; _swap_eligible
        -- now asks for "name:Great Shield", misses, and silently hands out a
        -- second free swap of an attachment the rules allow to move once per
        -- deploy phase (game_rules.md:142). Nothing prints, nothing refuses --
        -- the player just gets a swap back.
        --
        -- The keys are re-written in place on first read, so there is no new
        -- reset site and nothing else in the flow has to know.

        ---Two allies 0.5" apart, each holding one UNBOUND item -- the shape a
        ---pre-S27 save has, which is the only shape whose ledger needs migrating.
        ---@return string a, string b
        local function seed_legacy_pair()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 }, attachments = { "D67ItemA" } })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 }, attachments = { "D67ItemB" } })
            return a, b
        end

        it("re-keys a pre-S27 name-keyed ledger instead of refunding the swap", function()
            seed_legacy_pair()
            -- Exactly what a pre-S27 build wrote: the bare card NAME.
            State.deploy_state.swapped.player1 = { ["D67ItemA"] = true, ["D67ItemB"] = true }

            assert.are.equal(
                0,
                #Phases._get_swap_sources("player1"),
                "both attachments were already spent before the save -- offering either one again is a free "
                    .. "extra swap the rules do not allow"
            )
            local ledger = State.deploy_state.swapped.player1
            assert.is_true(ledger["name:D67ItemA"], "and the entry is re-keyed in the shape _swap_key now asks for")
            assert.is_true(ledger["name:D67ItemB"])
            assert.is_nil(ledger["D67ItemA"], "the old key must go, or the next writer sees two entries for one card")
            assert.is_nil(ledger["D67ItemB"])
        end)

        it("leaves a GUID key alone while re-keying a name key beside it", function()
            local a = seed("d67_a", "player1", { position = { 0, 1, 0 } })
            seed("d67_b", "player1", { position = { 0.5, 1, 0 }, attachments = { "D67ItemB" } })
            assert.is_true(saved_equip(a, "D67ItemA", "cardA"), "precondition: A's item is bound, B's is not")
            -- The mixed ledger a save taken AFTER S27 shipped but written over
            -- a game that started before it would carry.
            State.deploy_state.swapped.player1 = { ["cardA"] = true, ["D67ItemB"] = true }

            assert.are.equal(0, #Phases._get_swap_sources("player1"), "both sides are spent, by either key shape")
            local ledger = State.deploy_state.swapped.player1
            assert.is_true(
                ledger["cardA"],
                "a GUID key must survive untouched -- re-keying it to 'name:cardA' would refund the swap this "
                    .. "whole migration exists to stop"
            )
            assert.is_nil(ledger["name:cardA"])
            assert.is_true(ledger["name:D67ItemB"])
        end)

        it("is idempotent -- a second read changes nothing", function()
            seed_legacy_pair()
            State.deploy_state.swapped.player1 = { ["D67ItemA"] = true }

            Phases._get_swap_sources("player1")
            local after_one = {}
            for k, v in pairs(State.deploy_state.swapped.player1) do
                after_one[k] = v
            end
            Phases._get_swap_sources("player1")

            assert.are.same(after_one, State.deploy_state.swapped.player1)
            assert.are.same({ ["name:D67ItemA"] = true }, State.deploy_state.swapped.player1)
        end)

        it("a swap written after the migration still spends normally", function()
            -- Only A's item is pre-spent, and A has the slot to receive without
            -- giving -- so what is left is the one-way hand-over of B's item.
            local a = seed("d67_a", "player1", {
                position = { 0, 1, 0 },
                attachments = { "D67ItemA" },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            local b = seed("d67_b", "player1", { position = { 0.5, 1, 0 }, attachments = { "D67ItemB" } })
            State.deploy_state.swapped.player1 = { ["D67ItemA"] = true }

            -- S234 (changed deliberately): the SOURCE is the giver, so B opens
            -- the hand-over (the unit-level executor moved B's item from A's side).
            Phases._deploy_swap_execute("player1", b, a)

            assert.are.same(
                { "D67ItemA", "D67ItemB" },
                State.units[a].attachments,
                "A keeps its spent item and receives B's -- the migration must not spend B's too"
            )
            local ledger = State.deploy_state.swapped.player1
            assert.is_true(ledger["name:D67ItemA"], "the migrated entry stays spent")
            assert.is_true(ledger["name:D67ItemB"], "and the item that just moved is spent under the same shape")
        end)
    end)
end)

-- =========================================================
-- G1 fall-through: an answer no branch recognises must never freeze a phase
-- =========================================================
--
-- CONFIRMED LIVE 2026-08-09 on two callbacks in lua/phases.lua. Both handled
-- only the shapes their own DECISION_BTN_CHOICES entries emit, and had no else:
--
--   * deploy_equip_select, answered `{ card_name = "Ring of Vitality" }`
--   * action_choose_action, answered with the bare string "attack"
--
-- In both cases State.resolve_decision had already consumed the decision, so
-- falling off the end of the callback left State.pending_decision == nil with an
-- empty queue, nothing re-prompted and nothing printed. The phase was
-- recoverable only by calling the prompt function by hand. G1 says a decision
-- function must never leave an unrendered prompt; this is that same freeze,
-- reached from the ANSWER side rather than the render side.
--
-- Neither is reachable from a seat -- the HUD only ever emits values some branch
-- handles -- and both are trivially reachable by the Stage 3 bot, which composes
-- its own answers.
--
-- WHAT THESE SPECS MEASURE: the REACTION (a live prompt of the same type is
-- back), never the action. Asserting "the callback returned" would pass with the
-- fix reverted, which is this project signature failure mode -- so each one is
-- written to go red the moment its else-branch is removed, and was watched doing
-- exactly that on a scratchpad mirror before the fix landed.
--
-- A SIBLING describe with its own requires (G8): --shuffle must not be able to
-- run this block before the modules it needs are loaded.

describe("Phases decision fallthrough (G1)", function()
    require("config")
    require("state")
    require("events")
    require("hud_compat")
    -- Phases._action_execute reads Actions.frenzied_charge_required unguarded
    -- (`if Actions.frenzied_charge_required and ...` indexes the global), so the
    -- table-answer specs below need the real module present whatever order
    -- --shuffle picks. It is inert here: frenzied_charge_required returns false
    -- the moment act.frenzied_must_charge is unset.
    require("actions")
    require("phases")

    local saved_bridge, saved_ui_engine, saved_print, saved_apskills, saved_relics
    local msgs

    before_each(function()
        State.init()
        Events.reset()
        -- No auto-resolver: these specs answer by hand, which is the whole point.
        -- (The one that DOES arm it re-clears it before asserting.)
        State._decision_auto_resolver = nil
        State._last_decision_drain_error = nil

        saved_bridge = _G.Bridge
        _G.Bridge = {
            clear_unit_buttons = function() end,
            show_attack_target_buttons = function() end,
            show_activate_buttons = function() end,
            show_movement_range = function() end,
            hide_reinforcement_anchors = function() end,
            show_reinforcement_anchors = function() end,
            get_deployable_cards = function()
                return {}
            end,
        }
        saved_ui_engine = _G.UI_Engine
        _G.UI_Engine = { update = function() end }
        saved_apskills = _G.APSkills
        _G.APSkills = {
            get_available_skills = function()
                return {}
            end,
        }
        saved_relics = _G.ActiveRelics
        _G.ActiveRelics = {
            get_available = function()
                return {}
            end,
        }

        msgs = {}
        saved_print = _G.printToAll
        _G.printToAll = function(m)
            table.insert(msgs, m)
        end

        _G.CARD_DB = _G.CARD_DB or {}
        _G.CARD_DB["FallthroughSeeker"] = { card_type = "seeker", rank = "seeker", name = "FallthroughSeeker" }
        _G.CARD_DB["FallthroughItem"] = { card_type = "attachment", echo_cost = 1, name = "FallthroughItem" }
    end)

    after_each(function()
        _G.Bridge = saved_bridge
        _G.UI_Engine = saved_ui_engine
        _G.APSkills = saved_apskills
        _G.ActiveRelics = saved_relics
        _G.printToAll = saved_print
        -- Never let the recursion spec's resolver escape into another test: it
        -- answers every action_choose_action prompt with garbage forever.
        State._decision_auto_resolver = nil
        _G.CARD_DB["FallthroughSeeker"] = nil
        _G.CARD_DB["FallthroughItem"] = nil
    end)

    ---Stand one unit up mid-activation with its action prompt live. Shared by
    ---every action_choose_action spec below: one unit and no enemies, so
    ---_get_valid_attack_targets never reaches Combat and the specs measure the
    ---answer path and nothing else.
    ---@param uid string
    local function arm_action_prompt(uid)
        State.current_phase = "action"
        State.add_test_unit({
            unit_id = uid,
            owner = "player1",
            card_name = "FallthroughSeeker",
            position = { 0, 1, 0 },
        })
        State.current_activation = { unit_id = uid, ap = 2, skill_usage = {} }
        Phases._prompt_action()
    end

    ---Stand the deploy phase up in its `placing` sub-phase with one staged card.
    local function arm_deploy_place()
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "placing",
            staged = { player1 = { { card_name = "FallthroughSeeker" } }, player2 = {} },
            done = { player1 = false, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        State.active_player = "player1"
        Phases._prompt_deploy_place("player1")
    end

    ---Did anything printed name this decision type? The beacon is the second
    ---half of the contract: re-prompting alone leaves a bot looping on a
    ---rejected answer with no way to see which one was rejected.
    ---@param needle string
    ---@return boolean
    local function printed(needle)
        for _, m in ipairs(msgs) do
            if type(m) == "string" and m:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    it("action_choose_action fallthrough re-prompts instead of freezing the action phase", function()
        State.current_phase = "action"
        -- One unit and no enemies: _get_valid_attack_targets never reaches
        -- Combat, so this measures the callback and nothing else.
        State.add_test_unit({
            unit_id = "ft_atk",
            owner = "player1",
            card_name = "FallthroughSeeker",
            position = { 0, 1, 0 },
        })
        State.current_activation = { unit_id = "ft_atk", ap = 2, skill_usage = {} }

        Phases._prompt_action()
        assert.are.equal(
            "action_choose_action",
            State.pending_decision and State.pending_decision.type,
            "precondition: the prompt under test is actually up"
        )

        -- The exact live value. A seat can never send this -- DECISION_BTN_CHOICES
        -- emits `{ action = "attack", ... }` envelopes -- but a bot composing its
        -- own answer sends the bare verb, and used to get a frozen table for it.
        State.resolve_decision("attack")

        assert.is_not_nil(
            State.pending_decision,
            "an answer no branch handles must never leave the phase with no prompt (G1): resolve_decision has "
                .. "already consumed the decision, so falling off the end of the callback is a freeze, not a no-op"
        )
        assert.are.equal(
            "action_choose_action",
            State.pending_decision.type,
            "and it must be the SAME question re-asked -- a different prompt would silently move the turn on"
        )
        assert.are.equal(0, #(State._decision_queue or {}), "no residue on the queue either")
        assert.is_true(
            printed("action_choose_action"),
            "the beacon must NAME the decision, or a bot loops on a rejected answer with no way to see why"
        )
    end)

    it("deploy_equip_select fallthrough re-prompts instead of freezing the deploy phase", function()
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "item_equip",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = false, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        -- An attachment in hand is what keeps _prompt_deploy_equip from
        -- auto-skipping the sub-phase, so the prompt is raised for real.
        State.players.player1.hand = { "FallthroughItem" }
        State.players.player1.echo = 5

        Phases._prompt_deploy_equip("player1")
        assert.are.equal(
            "deploy_equip_select",
            State.pending_decision and State.pending_decision.type,
            "precondition: the prompt under test is actually up"
        )

        -- The exact live value: a card-name envelope, a shape this callback has
        -- never handled (it takes `{ swap = true }` or the string "done").
        State.resolve_decision({ card_name = "Ring of Vitality" })

        assert.is_not_nil(
            State.pending_decision,
            "an answer no branch handles must never leave the phase with no prompt (G1) -- live 2026-08-09 this "
                .. "needed a manual Phases._prompt_deploy_equip call to recover"
        )
        assert.are.equal(
            "deploy_equip_select",
            State.pending_decision.type,
            "and it must be the SAME question re-asked, NOT _deploy_player_done -- a bad answer must not cost the "
                .. "player their deploy turn"
        )
        assert.are.equal("player1", State.pending_decision.player_key, "and must not hand the seat over either")
        assert.are.equal(0, #(State._decision_queue or {}), "no residue on the queue either")
        assert.is_true(
            printed("deploy_equip_select"),
            "the beacon must NAME the decision, or a bot loops on a rejected answer with no way to see why"
        )
    end)

    -- The re-prompt must not become a NEW way to lose the turn: the equip
    -- fall-through passes `after_action = true` precisely so the auto-skip at the
    -- head of _prompt_deploy_equip cannot fire on the way back in. Without it, a
    -- player whose only remaining play has gone stale would have a bad ANSWER
    -- converted into a handed-off SEAT -- the same one-frame turn loss the swap
    -- tail already carries that flag to avoid.
    it("deploy_equip_select fallthrough keeps the panel open with nothing left to do", function()
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "item_equip",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = false, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        State.players.player1.hand = { "FallthroughItem" }
        State.players.player1.echo = 5

        Phases._prompt_deploy_equip("player1")
        assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)

        -- The board moves under the panel: the card that made this sub-phase
        -- worth entering is gone by the time the answer arrives.
        State.players.player1.hand = {}

        State.resolve_decision({ card_name = "Ring of Vitality" })

        assert.are.equal(
            "deploy_equip_select",
            State.pending_decision and State.pending_decision.type,
            "a plain re-prompt would auto-skip here and hand the seat to player2 in the same frame as a garbage "
                .. "answer -- opts.after_action is what forbids that"
        )
        assert.are.equal("player1", State.pending_decision.player_key)
    end)

    -- ---------------------------------------------------------------
    -- The fix above stopped one call frame short: action_choose_action's
    -- callback routes EVERY table to Phases._action_execute, whose if-chain had
    -- no else of its own. So a TABLE answer did not fall through the callback --
    -- it fell through the dispatcher, into the identical frozen state. Measured
    -- on a mirror with the full module set loaded:
    --
    --   PROBE [empty table]        pending=NIL_FROZEN beacon=no msgs=0
    --   PROBE [typo verb]          pending=NIL_FROZEN beacon=no msgs=0
    --   PROBE [charge no dest]     pending=NIL_FROZEN beacon=no msgs=0
    --   PROBE [bare string attack] pending=action_choose_action beacon=yes
    --
    -- The string case was the only one covered, and it is the ONE shape a bot is
    -- least likely to send: a bot composing its own answers builds the right
    -- envelope with the wrong verb.
    -- ---------------------------------------------------------------

    it("action_choose_action fallthrough re-prompts for a table answer whose verb is a typo", function()
        arm_action_prompt("ft_typo")
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)

        -- Right envelope, wrong verb -- exactly what a bot composing its own
        -- answers produces. `type(choice) == "table"` sends this to
        -- _action_execute, where no branch of the if-chain claims it.
        State.resolve_decision({ action = "atack" })

        assert.is_not_nil(
            State.pending_decision,
            "a table answer no VERB matches freezes the action phase the same way a bare string did -- the "
                .. "callback does not fall through, _action_execute does, and the observable state is identical"
        )
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.are.equal(0, #(State._decision_queue or {}), "no residue on the queue either")
        assert.is_true(printed("action_choose_action"), "and the beacon must name the decision")
    end)

    it("action_choose_action fallthrough re-prompts for an action-less table", function()
        arm_action_prompt("ft_bare")
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)

        -- Reachable with a MOUSE, not just by a bot: main.lua:564 resolves the
        -- pending decision with exactly this envelope for a granted-move drag,
        -- under a predicate (`Phases._action_mode == "granted_move"`) that
        -- action_choose_action's own context also satisfies. A leaked
        -- _action_mode plus one drag of the active standee lands here.
        State.resolve_decision({ destination = { 3, 1, 0 } })

        assert.is_not_nil(
            State.pending_decision,
            "an action-less table is choice.action == nil: it matches no branch and used to end the phase"
        )
        assert.are.equal("action_choose_action", State.pending_decision.type)

        -- And the degenerate shape, on the prompt that is back up.
        State.resolve_decision({})
        assert.are.equal(
            "action_choose_action",
            State.pending_decision and State.pending_decision.type,
            "an empty table is the same hole"
        )
    end)

    it("action_choose_action fallthrough re-prompts a RECOGNISED verb whose payload is incomplete", function()
        arm_action_prompt("ft_charge")
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)

        -- A distinct sub-hole from the two above: "charge" IS a branch of the
        -- if-chain, but the branch is a bare `if choice.destination then ... end`
        -- with no else, so a recognised verb missing ONE field falls through.
        -- Every sibling guards this -- _action_move opens with `if not dest then
        -- Phases._prompt_action() return end` -- charge alone did not.
        State.resolve_decision({ action = "charge" })

        assert.is_not_nil(
            State.pending_decision,
            "charge without a destination silently did nothing at all: no move, no beacon, no prompt"
        )
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.is_true(printed("action_choose_action"), "and it must say so, not just quietly re-ask")
    end)

    -- ---------------------------------------------------------------
    -- The re-prompt itself needs a bail-out. State.set_pending_decision invokes
    -- decision_data.callback(choice) INLINE whenever State._decision_auto_resolver
    -- is set (state.lua ~329-357), so re-prompting from inside an
    -- unrecognised-answer branch RECURSES. Measured before the bail-out landed,
    -- on this exact scenario: 193 nested calls, 193 printToAll beacons to every
    -- seat, then `C stack overflow` swallowed by set_pending_decision's own pcall
    -- into State._last_decision_drain_error.
    --
    -- lua/test_harness.lua arms that resolver at ~20 sites, so `run_test all` was
    -- one bad answer away from this; and a deterministic bot re-sending its
    -- rejected answer livelocks rather than merely hanging.
    -- ---------------------------------------------------------------

    it("the fallthrough re-prompt gives up instead of recursing to a C stack overflow", function()
        local answers = 0
        State._decision_auto_resolver = function(d)
            if d.type ~= "action_choose_action" then
                return nil
            end
            answers = answers + 1
            -- The live bad answer, resent forever -- a deterministic sender.
            return "attack"
        end

        arm_action_prompt("ft_loop")
        State._decision_auto_resolver = nil

        assert.is_true(answers >= 2, "precondition: the re-prompt must still happen at least once, got " .. answers)
        assert.is_true(
            answers <= 6,
            "an unrecognised answer must not re-raise without bound: 193 calls were measured before the bail-out, "
                .. "got "
                .. answers
        )
        assert.is_nil(
            State._last_decision_drain_error,
            "and nothing may blow the C stack into set_pending_decision's pcall: "
                .. tostring(State._last_decision_drain_error)
        )
        assert.is_true(
            printed("giving up"),
            "on giving up it must leave ONE clear beacon -- silence here is the freeze all over again"
        )
        assert.is_true(printed("action_choose_action"), "and that beacon must still name the decision")
    end)

    -- ---------------------------------------------------------------
    -- The give-up needs a PROGRAMMATIC signal, not just the chat line above.
    --
    -- state.lua already carries one (State._decision_gave_up / _reason /
    -- _count, plus the on_decision_gave_up event), and its own comment names
    -- this exact site as the other caller that should route through it. Until
    -- it did, the two give-ups were not symmetrical: the depth cap set the
    -- fields, this one printed and returned.
    --
    -- 🔴 And the asymmetry ran the WRONG WAY round. The depth cap is only
    -- reachable while State._decision_auto_resolver is installed -- both
    -- _auto_resolve_enter call sites (state.lua:535, :997) sit inside
    -- `if State._decision_auto_resolver then`, and that hook is set by specs
    -- and by lua/test_harness.lua and by nothing else. In a live seated game
    -- the depth give-up is therefore not merely rarer than this one, it is
    -- UNREACHABLE. The streak give-up is the only one a real client can trip
    -- -- and the client that trips it is the Stage 3 bot, which composes its
    -- own answers, cannot read chat, and so had the one give-up it can
    -- actually reach be the silent one.
    --
    -- The reason tag has to differ from "auto_resolve_depth" or the signal
    -- collapses back into one bit: a poller could see A give-up but not WHICH,
    -- and the two need opposite responses (fix the answer being sent vs. fix a
    -- callback that re-raises without converging).
    -- ---------------------------------------------------------------

    ---Drive the streak give-up: a deterministic sender that re-sends the same
    ---rejected answer until _unrecognised_answer stops asking.
    local function run_streak_give_up()
        State._decision_auto_resolver = function(d)
            if d.type ~= "action_choose_action" then
                return nil
            end
            return "attack"
        end
        arm_action_prompt("ft_signal")
        State._decision_auto_resolver = nil
    end

    it("records State._decision_gave_up so a bot can see the give-up without reading chat", function()
        run_streak_give_up()

        assert.are.equal(
            "action_choose_action",
            State._decision_gave_up,
            "the signal must NAME the prompt that will never resolve -- a bare boolean tells the sender "
                .. "nothing about which of its answers was rejected"
        )
        assert.are.equal(1, State._decision_gave_up_count, "and it is monotonic, so a poller can spot a NEW one")
    end)

    it("tags the streak give-up apart from the auto-resolve depth cap", function()
        run_streak_give_up()

        assert.are_not.equal(
            "auto_resolve_depth",
            State._decision_gave_up_reason,
            "these are opposite diagnoses: the depth cap means a callback re-raises without converging, this "
                .. "means the SENDER keeps sending an answer no branch claims. One tag for both is no tag"
        )
        assert.are.equal("string", type(State._decision_gave_up_reason), "and it must be a tag, not nil")
    end)

    it("fires on_decision_gave_up so the signal is push, not only poll", function()
        local seen = nil
        Events.on("on_decision_gave_up", function(payload)
            seen = payload
        end, { source_id = "phases_spec_streak_gave_up" })

        run_streak_give_up()
        Events.off("phases_spec_streak_gave_up")

        assert.is_not_nil(seen, "the bot that trips this one cannot read the chat beacon at all")
        assert.are.equal("action_choose_action", seen.type)
        assert.are_not.equal("auto_resolve_depth", seen.reason)
    end)

    -- ---------------------------------------------------------------
    -- Pins for the three fall-throughs nothing was measuring. Replacing any of
    -- these three branches with `do return end` left the file at 323 successes /
    -- 0 failures -- they were fixes with no test behind them.
    -- ---------------------------------------------------------------

    it("action_select_unit fallthrough re-prompts instead of stranding the activation", function()
        State.current_phase = "action"
        State.add_test_unit({
            unit_id = "ft_pick",
            owner = "player1",
            card_name = "FallthroughSeeker",
            position = { 0, 1, 0 },
        })

        Phases._prompt_activate("player1")
        assert.are.equal("action_select_unit", State.pending_decision and State.pending_decision.type)

        -- The context lists {unit_id, card_name, guid}; answering with the card
        -- name a human would read off the table misses the ONE key tested.
        State.resolve_decision({ card_name = "FallthroughSeeker" })

        assert.is_not_nil(
            State.pending_decision,
            "nobody would be activating: the phase had no prompt, an empty queue and no unit under activation"
        )
        assert.are.equal("action_select_unit", State.pending_decision.type)
        assert.are.equal("player1", State.pending_decision.player_key, "and the seat must not move")
        assert.is_nil(State.current_activation, "a rejected pick must not have begun an activation")
        assert.is_true(printed("action_select_unit"))
    end)

    it("deploy_select fallthrough re-prompts instead of stranding the staging step", function()
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "staging",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = false, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        State.active_player = "player1"

        Phases._prompt_deploy_stage("player1")
        assert.are.equal("deploy_select", State.pending_decision and State.pending_decision.type)

        -- Wrong key: this branch tests choice.card_name, the same near-miss the
        -- live deploy_equip_select freeze was.
        State.resolve_decision({ card = "FallthroughSeeker" })

        assert.is_not_nil(State.pending_decision, "staging had no prompt left and the deploy phase could not move")
        assert.are.equal("deploy_select", State.pending_decision.type)
        assert.is_false(State.deploy_state.done.player1, "and a bad answer must not end the player's deploy turn")
        assert.is_true(printed("deploy_select"))
    end)

    it("deploy_place fallthrough re-prompts and never force-finishes placement", function()
        arm_deploy_place()
        assert.are.equal("deploy_place", State.pending_decision and State.pending_decision.type)

        -- The recognised shape is {staged_idx=...}; a position-only drop answer
        -- misses it. The branch's own comment says it must never route to
        -- _deploy_player_done -- that would leave this staged card paid-for and
        -- invisible -- and until now nothing enforced that.
        State.resolve_decision({ position = { 5, 1, 5 } })

        assert.is_not_nil(State.pending_decision, "placement had no prompt left")
        assert.are.equal("deploy_place", State.pending_decision.type)
        assert.is_false(
            State.deploy_state.done.player1,
            "a bad answer must NOT force-finish placement: the staged card is already paid for, and finishing "
                .. "here strands it invisible"
        )
        assert.are.equal("player1", State.deploy_state.active_deployer, "and the seat must not move")
        assert.are.equal(1, #State.deploy_state.staged.player1, "the staged card is still there to be placed")
        assert.is_true(printed("deploy_place"))
    end)

    -- ---------------------------------------------------------------
    -- The beacon must not be able to abort the re-prompt it precedes.
    -- ---------------------------------------------------------------

    it("the beacon never stringifies a value it did not create", function()
        arm_deploy_place()
        assert.are.equal("deploy_place", State.pending_decision and State.pending_decision.type)

        -- Stand-in for a live TTS handle. deploy_place answers legitimately carry
        -- one (choice.standee_obj), deploy_select carries choice.card_obj, and
        -- this renderer runs on precisely the answers nobody validated. In TTS a
        -- stale handle raises a CLR NullReferenceException that BYPASSES pcall
        -- outright, so a beacon that touched one would take the flow down
        -- INSTEAD of re-prompting -- strictly worse than the freeze it diagnoses.
        -- busted can only model the polite version of that (a throwing
        -- __tostring, which resolve_decision's pcall does catch), and even the
        -- polite version eats the re-prompt.
        local hostile_handle = setmetatable({}, {
            __tostring = function()
                error("stale TTS handle: object has been destroyed")
            end,
        })

        State.resolve_decision({ standee_obj = hostile_handle })

        assert.is_not_nil(
            State.pending_decision,
            "the diagnostic threw on the way to the re-prompt, so the re-prompt never ran -- the beacon must "
                .. "render scalars only and name everything else by type"
        )
        assert.are.equal("deploy_place", State.pending_decision.type)
        assert.is_true(printed("deploy_place"), "and it must still print something useful")
    end)
end)
