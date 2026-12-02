-- S51 Stage 1a -- CA-33: a refreshed unit can activate again.
--
-- `Actions._update_player_done` used to only LATCH a seat's `_done` flag to
-- true once it had no un-exhausted units. A unit un-exhausted mid-phase (the
-- Endless Rage swift, `SpellsSwift._swift_resolvers.endless_rage`) left the
-- flag stuck at true: `get_next_activating_player` never offered that seat
-- again, and with the opponent out of units too the phase simply ended. The
-- flag is now DERIVED from live state on every call.
--
-- Driven through the real action-phase flow (start_action_phase -> picker ->
-- "end" -> `_action_after_activation`) and the real Endless Rage resolver.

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

_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
_G.Setup.populate_decks_from_table = _G.Setup.populate_decks_from_table or function() end

require("main")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

---@param uid string
---@param owner string
---@param opts table|nil
local function make_unit(uid, owner, opts)
    opts = opts or {}
    State.units[uid] = {
        guid = "guid_" .. uid,
        card_name = uid,
        owner = owner,
        position = { 0, 1, 0 },
        exhausted = opts.exhausted or false,
        health = 5,
        max_health = 5,
        conditions = {},
        attachments = {},
        deployed_this_round = false,
        stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
        skills = {},
    }
    return uid
end

---@return table decisions
local function capture_decisions()
    local decisions = {}
    State._on_pending_decision = function(d)
        table.insert(decisions, d)
        UI_Decision.show(d)
    end
    return decisions
end

---@param decisions table
---@return table|nil the most recent action_select_unit decision
local function last_picker(decisions)
    for i = #decisions, 1, -1 do
        if decisions[i].type == "action_select_unit" then
            return decisions[i]
        end
    end
    return nil
end

describe("S51 CA-33: a refreshed unit can activate again", function()
    local advance_calls

    before_each(function()
        State.init()
        Events.reset()
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = nil, player1_done = false, player2_done = false }
        Bridge._unit_buttons = {}
        Phases._action_mode = nil
        _G.HudCompat = _G.HudCompat or {}
        _G.HudCompat.set_activated = _G.HudCompat.set_activated or function() end
        _G.printToAll = function() end

        advance_calls = 0
        Phases.advance = function()
            advance_calls = advance_calls + 1
            return "end_phase"
        end
    end)

    ---Drive P1's u1 activation to its end, then P2's u2 activation to the
    ---point where it is live (selected, not yet ended).
    ---@param decisions table
    local function p1_done_then_p2_active(decisions)
        Phases.start_action_phase()
        assert.are.equal("player1", last_picker(decisions).player_key)
        State.resolve_decision({ unit_id = "u1" })
        Phases._action_execute({ action = "end" })
        assert.is_true(State.units.u1.exhausted)
        assert.is_true(State.activation_order.player1_done, "precondition: P1 is done after its only unit")
        assert.are.equal("player2", last_picker(decisions).player_key)
        State.resolve_decision({ unit_id = "u2" })
        assert.are.equal("u2", State.current_activation and State.current_activation.unit_id)
    end

    it("a done seat whose unit is refreshed mid-phase is offered the next activation", function()
        make_unit("u1", "player1")
        make_unit("u2", "player2")
        local decisions = capture_decisions()

        p1_done_then_p2_active(decisions)

        -- Endless Rage, cast by P1 during P2's activation, through the real resolver.
        SpellsSwift._swift_resolvers.endless_rage(nil, { "u1" }, "player1", nil)
        assert.is_false(State.units.u1.exhausted, "precondition: the resolver un-exhausted u1")

        local n_before = #decisions
        Phases._action_execute({ action = "end" })

        assert.are.equal(0, advance_calls, "the action phase must not end while u1 is refreshed")
        assert.are.equal("player1", Actions.get_next_activating_player())
        assert.is_false(State.activation_order.player1_done)
        assert.is_true(State.activation_order.player2_done)
        local picker = last_picker(decisions)
        assert.is_true(#decisions > n_before, "a new picker was raised")
        assert.are.equal("player1", picker.player_key)
        local listed = picker.context and picker.context.activatable or {}
        assert.are.equal(1, #listed)
        assert.are.equal("u1", listed[1].unit_id)
    end)

    -- F10: the player2 mirror. Without it a derivation that re-opens only
    -- player1 (player2_done left as a one-way latch) stays green.
    it("mirror: a done player2 whose unit is refreshed mid-phase is offered the next activation", function()
        State.initiative = "player2"
        State.active_player = "player2"
        make_unit("u1", "player1")
        make_unit("u2", "player2")
        local decisions = capture_decisions()

        Phases.start_action_phase()
        assert.are.equal("player2", last_picker(decisions).player_key, "precondition: initiative player2 opens")
        State.resolve_decision({ unit_id = "u2" })
        Phases._action_execute({ action = "end" })
        assert.is_true(State.units.u2.exhausted)
        assert.is_true(State.activation_order.player2_done, "precondition: P2 is done after its only unit")
        assert.are.equal("player1", last_picker(decisions).player_key)
        State.resolve_decision({ unit_id = "u1" })
        assert.are.equal("u1", State.current_activation and State.current_activation.unit_id)

        SpellsSwift._swift_resolvers.endless_rage(nil, { "u2" }, "player2", nil)
        assert.is_false(State.units.u2.exhausted, "precondition: the resolver un-exhausted u2")

        local n_before = #decisions
        Phases._action_execute({ action = "end" })

        assert.are.equal(0, advance_calls, "the action phase must not end while u2 is refreshed")
        assert.are.equal("player2", Actions.get_next_activating_player())
        assert.is_false(State.activation_order.player2_done)
        assert.is_true(State.activation_order.player1_done)
        local picker = last_picker(decisions)
        assert.is_true(#decisions > n_before, "a new picker was raised")
        assert.are.equal("player2", picker.player_key)
        local listed = picker.context and picker.context.activatable or {}
        assert.are.equal(1, #listed)
        assert.are.equal("u2", listed[1].unit_id)
    end)

    -- F14: no current path un-exhausts at a hand-off, so the queued picker's
    -- "other seat is due" drop is kept; a red beacon makes a future source
    -- that strands the phase visible. Built synthetically on purpose: the
    -- shape is unreachable through today's flow.
    describe("F14 queued-picker revalidate beacon", function()
        local lines
        before_each(function()
            lines = {}
            _G.printToAll = function(msg, color)
                table.insert(lines, { msg = tostring(msg), color = color })
            end
            State._on_pending_decision = function() end
        end)

        local function beacons()
            local n = 0
            for _, l in ipairs(lines) do
                if l.msg:find("BEACON F14", 1, true) then
                    n = n + 1
                end
            end
            return n
        end

        ---P1 done, P2 alone with a refreshed unit; P2's picker queued behind a
        ---blocker. Returns the blocker resolver.
        local function queue_p2_picker_behind_blocker()
            make_unit("u1", "player1", { exhausted = true })
            make_unit("u2", "player2")
            State.activation_order.last_player = "player2"
            State.set_pending_decision({ type = "s51_blocker", player_key = "player2", callback = function() end })
            Phases._prompt_activate("player2", { queue = true })
            assert.are.equal("s51_blocker", State.pending_decision.type, "precondition: the picker queued")
        end

        it("fires once, in red, when an un-exhaust strands the phase with no picker", function()
            queue_p2_picker_behind_blocker()
            State.units.u1.exhausted = false -- an un-exhaust at the hand-off
            State.resolve_decision("ok")

            assert.is_nil(State.pending_decision, "precondition: the drop left no prompt")
            assert.are.equal(1, beacons())
            for _, l in ipairs(lines) do
                if l.msg:find("BEACON F14", 1, true) then
                    assert.is_truthy(l.msg:find("player1", 1, true))
                    assert.are.same({ 1, 0.3, 0.3 }, l.color)
                end
            end
        end)

        it("stays silent when the picker is still due (no drop)", function()
            queue_p2_picker_behind_blocker()
            State.resolve_decision("ok")

            assert.are.equal("action_select_unit", State.pending_decision and State.pending_decision.type)
            assert.are.equal(0, beacons())
        end)

        it("stays silent on a drop while an activation is live (its raiser owns the prompt)", function()
            queue_p2_picker_behind_blocker()
            State.units.u1.exhausted = false
            State.current_activation = { unit_id = "u1", player_key = "player1" }
            State.resolve_decision("ok")

            assert.are.equal(0, beacons())
        end)
    end)

    it("both seats exhausted: the phase end fires exactly once", function()
        make_unit("u1", "player1")
        make_unit("u2", "player2")
        local decisions = capture_decisions()

        p1_done_then_p2_active(decisions)
        Phases._action_execute({ action = "end" })

        assert.are.equal(1, advance_calls)
        assert.is_nil(Actions.get_next_activating_player())
        assert.is_true(State.activation_order.player1_done)
        assert.is_true(State.activation_order.player2_done)
    end)

    it("derivation does not spuriously flip a seat: refreshed stays not-done, empty stays done", function()
        make_unit("u1", "player1", { exhausted = true })
        make_unit("u2", "player2")
        make_unit("u3", "player2", { exhausted = true })

        for _ = 1, 3 do
            Actions._update_player_done()
            assert.is_true(State.activation_order.player1_done)
            assert.is_false(State.activation_order.player2_done)
        end
        assert.are.equal("player2", Actions.get_next_activating_player())
    end)

    it("a re-opened seat closes again once its refreshed unit has activated", function()
        make_unit("u1", "player1")
        make_unit("u2", "player2")
        local decisions = capture_decisions()

        p1_done_then_p2_active(decisions)
        SpellsSwift._swift_resolvers.endless_rage(nil, { "u1" }, "player1", nil)
        Phases._action_execute({ action = "end" })
        assert.are.equal("player1", last_picker(decisions).player_key)
        assert.are.equal(0, advance_calls)

        State.resolve_decision({ unit_id = "u1" })
        assert.are.equal("u1", State.current_activation and State.current_activation.unit_id)
        Phases._action_execute({ action = "end" })

        assert.is_true(State.units.u1.exhausted)
        assert.is_true(State.activation_order.player1_done)
        assert.is_true(State.activation_order.player2_done)
        assert.are.equal(1, advance_calls)
    end)
end)
